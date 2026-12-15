# ---------- Logs de la API sin identidad administrada (limitación L5) ----------
# Container Insights con service principal usa el modo "legacy auth", que no logra conectarse
# ("Error resolving host during the onboarding request", run 49304682162). Y el modo moderno exige
# identidad administrada, que el directorio de la UDI no permite crear (L1).
#
# Alternativa: Fluent Bit (DaemonSet) lee los logs de la API en cada nodo y los envía a Log Analytics
# por la API de ingesta (Logs Ingestion API: endpoint de recolección + regla de recolección),
# autenticándose con el service principal del clúster. Los datos llegan a la tabla ApiCitas_CL con las
# mismas columnas que ContainerLogV2 (PodName, PodNamespace, ContainerName, LogMessage), así que las
# consultas, alertas y el tablero son los mismos.

locals {
  usar_fluent_bit = !var.container_insights
  tabla_logs      = var.container_insights ? "ContainerLogV2" : "ApiCitas_CL"
}

# Tabla propia en el workspace (azurerm no tiene un recurso para tablas personalizadas).
resource "azapi_resource" "tabla_api" {
  count     = local.usar_fluent_bit ? 1 : 0
  type      = "Microsoft.OperationalInsights/workspaces/tables@2022-10-01"
  name      = "ApiCitas_CL"
  parent_id = azurerm_log_analytics_workspace.la.id
  body = {
    properties = {
      retentionInDays = 30
      schema = {
        name = "ApiCitas_CL"
        columns = [
          { name = "TimeGenerated", type = "datetime" },
          { name = "PodName", type = "string" },
          { name = "PodNamespace", type = "string" },
          { name = "ContainerName", type = "string" },
          { name = "NodeName", type = "string" },
          { name = "LogMessage", type = "dynamic" },
        ]
      }
    }
  }
}

# La tabla tarda en estar disponible para las reglas de recolección: sin esta espera la regla
# falla con "InvalidPayload: Data collection rule is invalid" (run del 15/12/2026).
resource "time_sleep" "tabla_lista" {
  count           = local.usar_fluent_bit ? 1 : 0
  create_duration = "120s"
  depends_on      = [azapi_resource.tabla_api]
}

resource "azurerm_monitor_data_collection_endpoint" "logs" {
  count                         = local.usar_fluent_bit ? 1 : 0
  name                          = "dce-${local.prefijo}"
  resource_group_name           = azurerm_resource_group.rg.name
  location                      = azurerm_resource_group.rg.location
  kind                          = "Linux"
  public_network_access_enabled = true
  tags                          = local.etiquetas
}

# Regla de recolección: recibe lo que envía Fluent Bit (TimeGenerated, log, kubernetes) y lo
# transforma al esquema de la tabla.
resource "azurerm_monitor_data_collection_rule" "api" {
  count                       = local.usar_fluent_bit ? 1 : 0
  name                        = "dcr-api-${local.prefijo}"
  resource_group_name         = azurerm_resource_group.rg.name
  location                    = azurerm_resource_group.rg.location
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.logs[0].id
  tags                        = local.etiquetas

  stream_declaration {
    stream_name = "Custom-ApiCitasEntrada"
    column {
      name = "TimeGenerated"
      type = "datetime"
    }
    column {
      name = "log"
      type = "string"
    }
    column {
      name = "kubernetes"
      type = "dynamic"
    }
  }

  destinations {
    log_analytics {
      name                  = "workspace"
      workspace_resource_id = azurerm_log_analytics_workspace.la.id
    }
  }

  data_flow {
    streams       = ["Custom-ApiCitasEntrada"]
    destinations  = ["workspace"]
    output_stream = "Custom-ApiCitas_CL"
    transform_kql = "source | extend LogMessage = parse_json(log), PodName = tostring(kubernetes.pod_name), PodNamespace = tostring(kubernetes.namespace_name), ContainerName = tostring(kubernetes.container_name), NodeName = tostring(kubernetes.host) | project TimeGenerated, PodName, PodNamespace, ContainerName, NodeName, LogMessage"
  }

  depends_on = [time_sleep.tabla_lista]
}

# El service principal solo puede ENVIAR datos a esta regla (mínimo privilegio).
resource "azurerm_role_assignment" "fluent_bit_dcr" {
  count                            = local.usar_fluent_bit ? 1 : 0
  scope                            = azurerm_monitor_data_collection_rule.api[0].id
  role_definition_name             = "Monitoring Metrics Publisher"
  principal_id                     = var.aks_sp_object_id
  skip_service_principal_aad_check = true
}

resource "kubernetes_namespace_v1" "monitoreo" {
  count = local.usar_fluent_bit ? 1 : 0
  metadata {
    name   = "monitoreo"
    labels = local.etiquetas
  }
}

# Secreto del service principal para Fluent Bit (viene de TF_VAR_aks_sp_secret, nunca del repositorio).
resource "kubernetes_secret_v1" "fluent_bit" {
  count = local.usar_fluent_bit ? 1 : 0
  metadata {
    name      = "fluent-bit-azure"
    namespace = kubernetes_namespace_v1.monitoreo[0].metadata[0].name
  }
  data = {
    client_secret = var.aks_sp_secret
  }
}

resource "helm_release" "fluent_bit" {
  count      = local.usar_fluent_bit ? 1 : 0
  name       = "fluent-bit"
  repository = "https://fluent.github.io/helm-charts"
  chart      = "fluent-bit"
  version    = var.version_chart_fluent_bit
  namespace  = kubernetes_namespace_v1.monitoreo[0].metadata[0].name
  atomic     = true
  timeout    = 600

  values = [yamlencode({
    env = [{
      name      = "AZ_CLIENT_SECRET"
      valueFrom = { secretKeyRef = { name = "fluent-bit-azure", key = "client_secret" } }
    }]
    resources = {
      requests = { cpu = "20m", memory = "32Mi" }
      limits   = { memory = "128Mi" }
    }
    config = {
      # Solo los logs del contenedor "api" del namespace de la clínica.
      inputs  = <<-EOT
        [INPUT]
            Name              tail
            Path              /var/log/containers/*_${var.namespace_app}_api-*.log
            multiline.parser  cri
            Tag               kube.*
            Mem_Buf_Limit     10MB
            Skip_Long_Lines   On
            Refresh_Interval  10
      EOT
      filters = <<-EOT
        [FILTER]
            Name         kubernetes
            Match        kube.*
            Merge_Log    Off
            Keep_Log     On
            Labels       Off
            Annotations  Off
      EOT
      outputs = <<-EOT
        [OUTPUT]
            Name            azure_logs_ingestion
            Match           kube.*
            client_id       ${var.aks_sp_client_id}
            client_secret   $${AZ_CLIENT_SECRET}
            tenant_id       ${data.azurerm_client_config.actual.tenant_id}
            dce_url         ${azurerm_monitor_data_collection_endpoint.logs[0].logs_ingestion_endpoint}
            dcr_id          ${azurerm_monitor_data_collection_rule.api[0].immutable_id}
            table_name      ApiCitasEntrada
            time_generated  true
            time_key        TimeGenerated
            Compress        true
      EOT
    }
  })]

  depends_on = [kubernetes_secret_v1.fluent_bit, azurerm_role_assignment.fluent_bit_dcr]
}

# ---------- Alertas de nodos y pods con métricas de plataforma de AKS (sin agente) ----------
resource "azurerm_monitor_metric_alert" "nodos" {
  name                = "alerta-nodos-${local.prefijo}"
  resource_group_name = azurerm_resource_group.rg.name
  scopes              = [azurerm_kubernetes_cluster.aks.id]
  description         = "Algún nodo del clúster dejó de estar Ready (caída de un nodo o de una zona)."
  severity            = 1
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.etiquetas

  criteria {
    metric_namespace = "Microsoft.ContainerService/managedClusters"
    metric_name      = "kube_node_status_condition"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 0
    dimension {
      name     = "condition"
      operator = "Include"
      values   = ["Ready"]
    }
    dimension {
      name     = "status"
      operator = "Include"
      values   = ["false", "unknown"]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.correo.id
  }
}

resource "azurerm_monitor_metric_alert" "pods" {
  name                = "alerta-pods-${local.prefijo}"
  resource_group_name = azurerm_resource_group.rg.name
  scopes              = [azurerm_kubernetes_cluster.aks.id]
  description         = "Algún pod de la API dejó de estar listo (/apagar, /romper, /memoria, base de datos caída)."
  severity            = 1
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.etiquetas

  criteria {
    metric_namespace = "Microsoft.ContainerService/managedClusters"
    metric_name      = "kube_pod_status_ready"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 0
    dimension {
      name     = "namespace"
      operator = "Include"
      values   = [var.namespace_app]
    }
    dimension {
      name     = "condition"
      operator = "Include"
      values   = ["false"]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.correo.id
  }
}

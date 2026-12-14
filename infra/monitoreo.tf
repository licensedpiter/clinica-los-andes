# ---------- Monitoreo y alertas (bloque 4: requisitos 10 y 11) ----------
# Log Analytics recibe los logs de la API (ContainerLogV2) y el inventario de pods y nodos
# (Container Insights). Encima: un workbook (tablero), 4 alertas por correo y una consulta
# guardada que comprueba que los logs no exponen nombre ni CI de los pacientes.

resource "azurerm_log_analytics_workspace" "la" {
  name                = "log-${local.prefijo}"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = var.cuota_diaria_logs_gb # tope de gasto (requisito 13)
  tags                = local.etiquetas
}

# Container Insights recolecta stdout de los contenedores en el esquema ContainerLogV2, que
# convierte cada línea JSON de la API en un objeto consultable (LogMessage.evento, .ms, ...).
# kube-system se excluye para no pagar por logs del sistema.
resource "kubernetes_config_map_v1" "agente_monitoreo" {
  count = var.container_insights ? 1 : 0
  metadata {
    name      = "container-azm-ms-agentconfig"
    namespace = "kube-system"
  }
  data = {
    "schema-version"               = "v1"
    "config-version"               = "ver1"
    "log-data-collection-settings" = <<-EOT
      [log_collection_settings]
        [log_collection_settings.stdout]
          enabled = true
          exclude_namespaces = ["kube-system", "gatekeeper-system"]
        [log_collection_settings.stderr]
          enabled = true
          exclude_namespaces = ["kube-system", "gatekeeper-system"]
        [log_collection_settings.env_var]
          enabled = false
        [log_collection_settings.schema]
          containerlog_schema_version = "v2"
    EOT
  }
}

locals {
  # Peticiones atendidas por la API, a partir de su log estructurado.
  kql_peticiones = <<-KQL
    ContainerLogV2
    | where PodNamespace == "${var.namespace_app}" and ContainerName == "api"
    | extend d = todynamic(LogMessage)
    | extend evento = tostring(d.evento), ms = todouble(d.ms)
    | where evento in ("consulta_citas", "cita_creada", "error_consulta_citas", "error_crear_cita")
    | extend error = evento startswith "error_"
  KQL

  # Citas registradas cuyo nombre o CI NO aparece enmascarado (debe dar 0, requisito 11).
  kql_datos_personales = <<-KQL
    ContainerLogV2
    | where PodNamespace == "${var.namespace_app}" and ContainerName == "api"
    | extend d = todynamic(LogMessage)
    | where tostring(d.evento) == "cita_creada"
    | extend paciente = tostring(d.paciente), ci = tostring(d.ci)
    | summarize citas_registradas = count(),
                sin_enmascarar = countif(paciente !contains "*" or ci !contains "*"),
                ejemplo_paciente = take_any(paciente), ejemplo_ci = take_any(ci)
  KQL
}

# El servicio de alertas tarda en "ver" un workspace recién creado; sin esta espera, algunas
# alertas fallan con "The workspace could not be found" (run 49188235554).
resource "time_sleep" "workspace_listo" {
  create_duration = "90s"
  depends_on      = [azurerm_log_analytics_workspace.la]
}

# ---------- Alertas por correo (requisito 10) ----------
resource "azurerm_monitor_action_group" "correo" {
  name                = "ag-${local.prefijo}"
  resource_group_name = azurerm_resource_group.rg.name
  short_name          = "clinica"
  tags                = local.etiquetas

  dynamic "email_receiver" {
    for_each = var.correos_alertas
    content {
      name                    = "correo-${email_receiver.key}"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }
}

locals {
  alertas = {
    errores = {
      nombre      = "API: tasa de errores mayor a ${var.umbral_errores_pct} %"
      descripcion = "Más del ${var.umbral_errores_pct} % de las peticiones fallaron en 5 minutos (p. ej. ERROR_RATE o base de datos caída)."
      severidad   = 1
      columna     = "tasa_error"
      umbral      = var.umbral_errores_pct
      consulta    = <<-KQL
        ${local.kql_peticiones}
        | summarize total = count(), errores = countif(error)
        | where total >= 5
        | extend tasa_error = 100.0 * errores / total
      KQL
    }
    latencia = {
      nombre      = "API: latencia p95 mayor a ${var.umbral_p95_ms} ms"
      descripcion = "El percentil 95 de las peticiones exitosas superó ${var.umbral_p95_ms} ms en 5 minutos (p. ej. LATENCIA_EXTRA_MS)."
      severidad   = 2
      columna     = "p95_ms"
      umbral      = var.umbral_p95_ms
      consulta    = <<-KQL
        ${local.kql_peticiones}
        | where not(error)
        | summarize p95_ms = percentile(ms, 95)
      KQL
    }
    reinicios = {
      nombre      = "API: contenedores reiniciados"
      descripcion = "Algún contenedor de la API se reinició en 5 minutos (/apagar, /romper, /memoria u OOMKilled)."
      severidad   = 1
      columna     = "reinicios"
      umbral      = 0
      consulta    = <<-KQL
        KubePodInventory
        | where Namespace == "${var.namespace_app}" and ContainerName endswith "/api"
        | summarize r = max(ContainerRestartCount) - min(ContainerRestartCount) by ContainerName, Name
        | summarize reinicios = sum(r)
      KQL
    }
    nodos = {
      nombre      = "AKS: nodo no disponible"
      descripcion = "Algún nodo del clúster dejó de estar Ready (caída de una zona o del nodo)."
      severidad   = 1
      columna     = "nodos_no_listos"
      umbral      = 0
      consulta    = <<-KQL
        KubeNodeInventory
        | summarize arg_max(TimeGenerated, Status) by Computer
        | summarize nodos_no_listos = countif(Status !contains "Ready" or Status contains "NotReady")
      KQL
    }
  }
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "alerta" {
  for_each            = local.alertas
  name                = "alerta-${each.key}-${local.prefijo}"
  display_name        = each.value.nombre
  description         = each.value.descripcion
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  scopes              = [azurerm_log_analytics_workspace.la.id]
  severity            = each.value.severidad

  evaluation_frequency = "PT5M"
  window_duration      = "PT5M"
  # Las tablas ContainerLogV2/KubePodInventory recién existen cuando llegan los primeros datos.
  skip_query_validation   = true
  auto_mitigation_enabled = true

  criteria {
    query                   = each.value.consulta
    time_aggregation_method = "Maximum"
    metric_measure_column   = each.value.columna
    operator                = "GreaterThan"
    threshold               = each.value.umbral
    failing_periods {
      minimum_failing_periods_to_trigger_alert = 1
      number_of_evaluation_periods             = 1
    }
  }

  action {
    action_groups = [azurerm_monitor_action_group.correo.id]
  }

  tags = local.etiquetas

  depends_on = [time_sleep.workspace_listo]
}

# ---------- Consulta guardada: datos personales en logs (requisito 11) ----------
resource "azurerm_log_analytics_saved_search" "datos_personales" {
  name                       = "datos-personales-en-logs"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.la.id
  category                   = "Clinica Los Andes"
  display_name               = "Citas con nombre o CI sin enmascarar (debe ser 0)"
  query                      = local.kql_datos_personales
}

# ---------- Tablero (workbook) ----------
resource "random_uuid" "tablero" {}

resource "azurerm_application_insights_workbook" "tablero" {
  name                = random_uuid.tablero.result
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  display_name        = "Clínica Los Andes - API de citas (${var.entorno})"
  source_id           = lower(azurerm_log_analytics_workspace.la.id)
  category            = "workbook"
  tags                = local.etiquetas

  data_json = jsonencode({
    version = "Notebook/1.0"
    items = [
      { type = 1, name = "titulo", content = { json = "## API de citas · SLO de disponibilidad: ${var.slo_disponibilidad_pct} % · latencia p95 < ${var.umbral_p95_ms} ms" } },
      {
        type = 9, name = "parametros"
        content = {
          version = "KqlParameterItem/1.0"
          parameters = [{
            name  = "Rango", type = 4, isRequired = true
            value = { durationMs = 3600000 }
            typeSettings = { selectableValues = [
              { durationMs = 900000 }, { durationMs = 3600000 }, { durationMs = 14400000 },
              { durationMs = 86400000 }, { durationMs = 604800000 }
            ] }
          }]
        }
      },
      {
        type = 3, name = "slo", customWidth = "50"
        content = {
          version                  = "KqlItem/1.0", size = 4, title = "Disponibilidad vs. SLO", visualization = "tiles"
          queryType                = 0, resourceType = "microsoft.operationalinsights/workspaces"
          timeContextFromParameter = "Rango"
          query                    = "${local.kql_peticiones}\n| summarize peticiones = count(), errores = countif(error), p95_ms = round(percentile(ms, 95), 0)\n| extend disponibilidad_pct = round(100.0 * (peticiones - errores) / peticiones, 3), slo_pct = ${var.slo_disponibilidad_pct}\n| extend cumple_slo = iff(disponibilidad_pct >= slo_pct, 'SI', 'NO')"
        }
      },
      {
        type = 3, name = "nodos", customWidth = "50"
        content = {
          version                  = "KqlItem/1.0", size = 4, title = "Nodos y réplicas de la API", visualization = "table"
          queryType                = 0, resourceType = "microsoft.operationalinsights/workspaces"
          timeContextFromParameter = "Rango"
          query                    = "KubeNodeInventory\n| summarize arg_max(TimeGenerated, Status, Labels) by Computer\n| extend zona = tostring(parse_json(Labels)[0]['topology.kubernetes.io/zone'])\n| join kind=leftouter (KubePodInventory | where Namespace == '${var.namespace_app}' and Name startswith 'api-citas' | summarize arg_max(TimeGenerated, PodStatus) by Name, Computer | where PodStatus == 'Running' | summarize replicas_api = count() by Computer) on Computer\n| project nodo = Computer, zona, estado = Status, replicas_api = coalesce(replicas_api, 0)"
        }
      },
      {
        type = 3, name = "trafico", customWidth = "50"
        content = {
          version                  = "KqlItem/1.0", size = 0, title = "Tráfico por minuto (exitosas y errores)", visualization = "timechart"
          queryType                = 0, resourceType = "microsoft.operationalinsights/workspaces"
          timeContextFromParameter = "Rango"
          query                    = "${local.kql_peticiones}\n| summarize exitosas = countif(not(error)), errores = countif(error) by bin(TimeGenerated, 1m)"
        }
      },
      {
        type = 3, name = "latencia", customWidth = "50"
        content = {
          version                  = "KqlItem/1.0", size = 0, title = "Latencia p95 (ms)", visualization = "timechart"
          queryType                = 0, resourceType = "microsoft.operationalinsights/workspaces"
          timeContextFromParameter = "Rango"
          query                    = "${local.kql_peticiones}\n| where not(error)\n| summarize p95_ms = percentile(ms, 95), umbral_ms = ${var.umbral_p95_ms} by bin(TimeGenerated, 1m)"
        }
      },
      {
        type = 3, name = "errores", customWidth = "50"
        content = {
          version                  = "KqlItem/1.0", size = 0, title = "Tasa de errores (%)", visualization = "timechart"
          queryType                = 0, resourceType = "microsoft.operationalinsights/workspaces"
          timeContextFromParameter = "Rango"
          query                    = "${local.kql_peticiones}\n| summarize tasa_error = 100.0 * countif(error) / count() by bin(TimeGenerated, 1m)"
        }
      },
      {
        type = 3, name = "reinicios", customWidth = "50"
        content = {
          version                  = "KqlItem/1.0", size = 0, title = "Réplicas y reinicios de la API", visualization = "timechart"
          queryType                = 0, resourceType = "microsoft.operationalinsights/workspaces"
          timeContextFromParameter = "Rango"
          query                    = "KubePodInventory\n| where Namespace == '${var.namespace_app}' and Name startswith 'api-citas'\n| summarize replicas_running = dcountif(Name, PodStatus == 'Running'), reinicios = max(ContainerRestartCount) by bin(TimeGenerated, 1m)"
        }
      },
      {
        type = 3, name = "datos", customWidth = "100"
        content = {
          version                  = "KqlItem/1.0", size = 4, title = "Protección de datos: citas con nombre o CI sin enmascarar (debe ser 0)", visualization = "table"
          queryType                = 0, resourceType = "microsoft.operationalinsights/workspaces"
          timeContextFromParameter = "Rango"
          query                    = local.kql_datos_personales
        }
      }
    ]
  })
}

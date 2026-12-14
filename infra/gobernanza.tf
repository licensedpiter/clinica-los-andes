# ---------- Política de etiquetas sobre el grupo de la plataforma (bloque 5: requisito 13) ----------
# La definición vive en la capa base (infra/base). Aquí se asigna al grupo de recursos del entorno.
# Alcance: el grupo del proyecto, no toda la suscripción: Azure y AKS crean por su cuenta grupos sin
# etiquetas (MC_*, NetworkWatcherRG) que una asignación a nivel de suscripción bloquearía.
# Ver docs/gobernanza.md.

data "azurerm_policy_definition" "etiquetas" {
  count = var.politica_etiquetas ? 1 : 0
  name  = "exigir-etiquetas-clinica"
}

resource "azurerm_resource_group_policy_assignment" "etiquetas" {
  count                = var.politica_etiquetas ? 1 : 0
  name                 = "exigir-etiquetas"
  display_name         = "Exigir etiquetas centro_costo, entorno y propietario"
  resource_group_id    = azurerm_resource_group.rg.id
  policy_definition_id = data.azurerm_policy_definition.etiquetas[0].id
  parameters           = jsonencode({ efecto = { value = "Deny" } })

  # Se asigna al final: algunos servicios (p. ej. la solución ContainerInsights que crea el agente
  # de monitoreo) escriben recursos propios en el grupo al crearse.
  depends_on = [
    azurerm_kubernetes_cluster.aks,
    azurerm_postgresql_flexible_server.bd,
    azurerm_key_vault_secret.bd,
    azurerm_application_insights_workbook.tablero,
    azurerm_monitor_scheduled_query_rules_alert_v2.alerta,
    azurerm_log_analytics_saved_search.datos_personales,
  ]
}

output "etiquetas_texto" {
  description = "Etiquetas en formato clave=valor (para la IP pública del Service)"
  value       = join(",", [for k, v in local.etiquetas : "${k}=${v}"])
}

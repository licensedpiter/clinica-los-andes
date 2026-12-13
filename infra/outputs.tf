output "grupo_recursos" {
  value = azurerm_resource_group.rg.name
}

output "aks_nombre" {
  value = azurerm_kubernetes_cluster.aks.name
}

output "acr_servidor" {
  value = azurerm_container_registry.acr.login_server
}

output "comando_credenciales" {
  value = "az aks get-credentials -g ${azurerm_resource_group.rg.name} -n ${azurerm_kubernetes_cluster.aks.name} --overwrite-existing"
}

# ---------- Bloque 2 ----------
output "bd_servidor" {
  description = "Nombre DNS privado de PostgreSQL (DB_HOST de la API)"
  value       = azurerm_postgresql_flexible_server.bd.fqdn
}

output "key_vault_nombre" {
  value = azurerm_key_vault.kv.name
}

output "namespace_app" {
  value = kubernetes_namespace_v1.app.metadata[0].name
}

# Manifiestos que el workflow aplica con kubectl después del apply (ver secretos-aks.tf).
output "manifiesto_secretos" {
  value = templatefile("${path.module}/plantillas/secret-provider-class.yaml.tftpl", local.datos_manifiestos)
}

output "manifiesto_verificacion" {
  value = templatefile("${path.module}/plantillas/verificar-bd.yaml.tftpl", local.datos_manifiestos)
}

# ---------- Bloque 3 ----------
output "acr_nombre" {
  value = azurerm_container_registry.acr.name
}

output "manifiesto_app" {
  description = "Deployment, PDB, HPA y Service de la API. El workflow reemplaza __TAG__ por el tag de la imagen"
  value       = templatefile("${path.module}/plantillas/api-citas.yaml.tftpl", local.datos_app)
}

# ---------- Bloque 4 ----------
output "log_analytics_nombre" {
  value = azurerm_log_analytics_workspace.la.name
}

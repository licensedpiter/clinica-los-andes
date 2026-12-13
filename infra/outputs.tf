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

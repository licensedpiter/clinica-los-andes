output "vnet_id" {
  value = azurerm_virtual_network.vnet.id
}

output "subred_aks_id" {
  value = azurerm_subnet.aks.id
}

output "subred_db_id" {
  value = azurerm_subnet.db.id
}

# Módulo propio de red: VNet, subred del clúster, subred de la base de datos y sus NSG.

resource "azurerm_virtual_network" "vnet" {
  name                = "vnet-${var.prefijo}"
  location            = var.ubicacion
  resource_group_name = var.grupo_recursos
  address_space       = [var.espacio_vnet]
  tags                = var.etiquetas
}

# ---------- Subred del clúster AKS ----------
resource "azurerm_subnet" "aks" {
  name                 = "snet-aks"
  resource_group_name  = var.grupo_recursos
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.prefijo_subred_aks]
  service_endpoints    = ["Microsoft.KeyVault"]
}

resource "azurerm_network_security_group" "aks" {
  name                = "nsg-aks-${var.prefijo}"
  location            = var.ubicacion
  resource_group_name = var.grupo_recursos
  tags                = var.etiquetas

  # Pacientes y personal llegan a la API por HTTP a través del balanceador.
  security_rule {
    name                       = "permitir-http-internet"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
  # Las reglas por defecto de Azure ya permiten el tráfico interno de la VNet
  # (nodo a nodo) y las sondas del balanceador (AzureLoadBalancer), y bloquean
  # el resto de entradas desde Internet (DenyAllInBound).
}

resource "azurerm_subnet_network_security_group_association" "aks" {
  subnet_id                 = azurerm_subnet.aks.id
  network_security_group_id = azurerm_network_security_group.aks.id
}

# ---------- Subred de la base de datos ----------
resource "azurerm_subnet" "db" {
  name                 = "snet-db"
  resource_group_name  = var.grupo_recursos
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.prefijo_subred_db]

  # PostgreSQL Flexible con acceso privado (VNet integration) exige una subred delegada.
  delegation {
    name = "postgres"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_network_security_group" "db" {
  name                = "nsg-db-${var.prefijo}"
  location            = var.ubicacion
  resource_group_name = var.grupo_recursos
  tags                = var.etiquetas

  # Solo el clúster puede hablar con PostgreSQL, y solo por el puerto 5432.
  security_rule {
    name                       = "permitir-postgres-desde-aks"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "5432"
    source_address_prefix      = var.prefijo_subred_aks
    destination_address_prefix = var.prefijo_subred_db
  }

  # Tráfico interno del propio servicio PostgreSQL dentro de su subred (Azure lo pide
  # para la subred delegada; sin esto fallan la réplica y algunas operaciones de mantenimiento).
  security_rule {
    name                       = "permitir-interno-db"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = var.prefijo_subred_db
    destination_address_prefix = var.prefijo_subred_db
  }

  # Bloquea cualquier otro tráfico interno hacia la base de datos
  # (anula el AllowVnetInBound por defecto, que dejaría pasar todo desde la VNet).
  security_rule {
    name                       = "denegar-resto-vnet"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "db" {
  subnet_id                 = azurerm_subnet.db.id
  network_security_group_id = azurerm_network_security_group.db.id
}

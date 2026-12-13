locals {
  prefijo = "clinica-${var.entorno}"

  # Etiquetas obligatorias en todos los recursos (requisito 13).
  etiquetas = {
    centro_costo = var.centro_costo
    entorno      = var.entorno
    propietario  = var.propietario
  }
}

# Sufijo aleatorio para nombres que deben ser únicos en todo Azure (ACR, Key Vault).
resource "random_string" "sufijo" {
  length  = 5
  upper   = false
  special = false
}

resource "azurerm_resource_group" "rg" {
  name     = "rg-${local.prefijo}"
  location = var.ubicacion
  tags     = local.etiquetas
}

# ---------- Red (módulo propio) ----------
module "red" {
  source         = "./modules/red"
  prefijo        = local.prefijo
  ubicacion      = azurerm_resource_group.rg.location
  grupo_recursos = azurerm_resource_group.rg.name
  etiquetas      = local.etiquetas
}

# ---------- Registro de contenedores privado ----------
resource "azurerm_container_registry" "acr" {
  name                = "acrclinica${random_string.sufijo.result}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  sku                 = "Basic"
  admin_enabled       = false # sin usuario administrador (requisito 3)
  tags                = local.etiquetas
}

# ---------- Clúster AKS ----------
resource "azurerm_kubernetes_cluster" "aks" {
  name                = "aks-${local.prefijo}"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  dns_prefix          = "aks-${local.prefijo}"
  sku_tier            = "Free"
  tags                = local.etiquetas

  default_node_pool {
    name                        = "sistema"
    vm_size                     = var.tamano_nodo
    node_count                  = var.cantidad_nodos
    zones                       = var.zonas # un nodo por zona
    vnet_subnet_id              = module.red.subred_aks_id
    os_disk_size_gb             = 30
    temporary_name_for_rotation = "tmprot"
    tags                        = local.etiquetas
  }

  identity {
    type = "SystemAssigned"
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "10.0.0.0/16"
    dns_service_ip      = "10.0.0.10"
    load_balancer_sku   = "standard"
  }

  # Preparado para el bloque 2: los pods leen secretos de Key Vault con su propia identidad.
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  key_vault_secrets_provider {
    secret_rotation_enabled = true
  }
}

# El clúster descarga imágenes del ACR con su propia identidad (kubelet), sin contraseñas.
resource "azurerm_role_assignment" "aks_acrpull" {
  scope                            = azurerm_container_registry.acr.id
  role_definition_name             = "AcrPull"
  principal_id                     = azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
  skip_service_principal_aad_check = true
}

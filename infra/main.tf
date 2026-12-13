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

  # Identidad del clúster. Lo ideal es una identidad administrada (sin contraseñas), pero el
  # directorio de la UDI no tiene cupo para crearla (ver docs/limitaciones.md, L1).
  # Con usar_identidad_administrada = false se usa el service principal ya existente.
  dynamic "identity" {
    for_each = var.usar_identidad_administrada ? [1] : []
    content {
      type = "SystemAssigned"
    }
  }

  dynamic "service_principal" {
    for_each = var.usar_identidad_administrada ? [] : [1]
    content {
      client_id     = var.aks_sp_client_id
      client_secret = var.aks_sp_secret
    }
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "10.0.0.0/16"
    dns_service_ip      = "10.0.0.10"
    load_balancer_sku   = "standard"
  }

  # Lectura de secretos de Key Vault: el add-on de AKS crea otra identidad administrada,
  # así que solo se activa si hay cupo. Si no, se instala el CSI driver con Helm (bloque 2).
  oidc_issuer_enabled       = var.usar_identidad_administrada
  workload_identity_enabled = var.usar_identidad_administrada

  # Container Insights (bloque 4). Con service principal (L1) el agente usa la clave del
  # workspace en vez de una identidad administrada.
  dynamic "oms_agent" {
    for_each = var.container_insights ? [1] : []
    content {
      log_analytics_workspace_id      = azurerm_log_analytics_workspace.la.id
      msi_auth_for_monitoring_enabled = var.usar_identidad_administrada
    }
  }

  dynamic "key_vault_secrets_provider" {
    for_each = var.usar_identidad_administrada ? [1] : []
    content {
      secret_rotation_enabled = true
    }
  }
}

# El clúster descarga imágenes del ACR con su identidad (kubelet o service principal),
# nunca con el usuario administrador del registro.
resource "azurerm_role_assignment" "aks_acrpull" {
  scope                = azurerm_container_registry.acr.id
  role_definition_name = "AcrPull"
  principal_id = (var.usar_identidad_administrada
    ? azurerm_kubernetes_cluster.aks.kubelet_identity[0].object_id
  : var.aks_sp_object_id)
  skip_service_principal_aad_check = true
}

# ---------- Key Vault (bloque 2) ----------
# Guarda la contraseña de PostgreSQL (y la clave CMK si se activa).
# Permisos con RBAC de Azure (no access policies) y firewall cerrado por defecto.

data "azurerm_client_config" "actual" {}

locals {
  # Quién lee el secreto desde el clúster:
  # - ideal: la identidad que crea el add-on de Key Vault de AKS;
  # - con la limitación L1: el service principal del clúster.
  lector_kv_object_id = (var.usar_identidad_administrada
    ? azurerm_kubernetes_cluster.aks.key_vault_secrets_provider[0].secret_identity[0].object_id
  : var.aks_sp_object_id)
}

resource "azurerm_key_vault" "kv" {
  name                       = "kv-clinica-${random_string.sufijo.result}"
  location                   = azurerm_resource_group.rg.location
  resource_group_name        = azurerm_resource_group.rg.name
  tenant_id                  = data.azurerm_client_config.actual.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
  # Recomendación de Defender for Cloud (requisito 9): un secreto borrado por error o por un atacante
  # se puede recuperar durante 7 días. También la exige la CMK de PostgreSQL. No se puede desactivar.
  purge_protection_enabled = true
  tags                     = local.etiquetas

  # Firewall: todo cerrado salvo
  #  - la subred del clúster (tiene service endpoint Microsoft.KeyVault, ver módulo red);
  #  - las IP de administración (el runner de GitHub Actions, que escribe el secreto);
  #  - los servicios de confianza de Azure.
  network_acls {
    default_action             = "Deny"
    bypass                     = "AzureServices"
    virtual_network_subnet_ids = [module.red.subred_aks_id]
    ip_rules                   = var.ips_permitidas
  }
}

# Terraform (la identidad con la que corre: el service principal de GitHub) escribe el secreto.
resource "azurerm_role_assignment" "terraform_secretos" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.actual.object_id
}

resource "azurerm_role_assignment" "terraform_claves" {
  count                = var.cmk_habilitado ? 1 : 0
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.actual.object_id
}

# El clúster solo puede LEER secretos (mínimo privilegio).
resource "azurerm_role_assignment" "aks_lector_secretos" {
  scope                            = azurerm_key_vault.kv.id
  role_definition_name             = "Key Vault Secrets User"
  principal_id                     = local.lector_kv_object_id
  skip_service_principal_aad_check = true
}

# Espera a que los permisos de RBAC se propaguen (si no, el primer apply da 403).
resource "time_sleep" "rbac_kv" {
  create_duration = "60s"
  depends_on = [
    azurerm_role_assignment.terraform_secretos,
    azurerm_role_assignment.terraform_claves,
  ]
}

resource "azurerm_key_vault_secret" "bd" {
  name         = "db-password"
  value        = random_password.bd.result
  key_vault_id = azurerm_key_vault.kv.id
  content_type = "password"
  tags         = local.etiquetas

  depends_on = [time_sleep.rbac_kv]
}

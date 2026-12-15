# ---------- PostgreSQL Flexible Server con acceso privado (bloque 2) ----------
# El servidor vive dentro de snet-db (subred delegada del módulo de red) y no tiene IP pública.
# Solo el clúster llega a él por el puerto 5432 (NSG nsg-db).

# Toda la red es meramente Privada y se resolverá de manera interna segun lo requiere la documentación.
# Zona DNS privada: el nombre del servidor se resuelve a su IP interna (10.20.2.x) dentro de la VNet.
# Azure exige que termine en .postgres.database.azure.com.
resource "azurerm_private_dns_zone" "postgres" {
  name                = "${local.prefijo}.private.postgres.database.azure.com"
  resource_group_name = azurerm_resource_group.rg.name
  tags                = local.etiquetas
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  name                  = "enlace-${local.prefijo}"
  resource_group_name   = azurerm_resource_group.rg.name
  private_dns_zone_name = azurerm_private_dns_zone.postgres.name
  virtual_network_id    = module.red.vnet_id
  registration_enabled  = false
  tags                  = local.etiquetas
}

# Contraseña generada por Terraform: nadie la escribe ni la conoce. Se guarda en Key Vault
# (keyvault.tf) y el pod la lee como archivo en /mnt/secretos/db-password.
resource "random_password" "bd" {
  length           = 24
  special          = true
  override_special = "-_.~" # caracteres seguros en cadenas de conexión
  min_lower        = 2
  min_upper        = 2
  min_numeric      = 2
  min_special      = 2
}

resource "azurerm_postgresql_flexible_server" "bd" {
  # nombre_servidor_bd: para adoptar un servidor restaurado (docs/recuperacion.md, camino A).
  name                = coalesce(var.nombre_servidor_bd, "psql-${local.prefijo}-${random_string.sufijo.result}")
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  version             = var.version_postgres
  sku_name            = var.sku_bd
  storage_mb          = var.almacenamiento_bd_mb
  auto_grow_enabled   = false
  zone                = var.zona_bd

  # Respaldos automáticos: permiten restaurar la base a cualquier momento.
  backup_retention_days        = var.retencion_respaldos_dias
  geo_redundant_backup_enabled = false

  # Acceso privado: subred delegada + zona DNS privada, sin acceso público.
  delegated_subnet_id           = module.red.subred_db_id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id
  public_network_access_enabled = false

  administrator_login    = var.usuario_bd
  administrator_password = random_password.bd.result

  authentication {
    password_auth_enabled         = true
    active_directory_auth_enabled = false
  }

  # Claude generó esta parte...
  # ---- Cifrado con clave propia (CMK). Desactivado por la limitación L1 ----
  # Azure exige una identidad administrada asignada por el usuario para leer la clave,
  # y el directorio de la UDI no tiene cupo para crearla. Ver docs/limitaciones.md.
  dynamic "identity" {
    for_each = var.cmk_habilitado ? [1] : []
    content {
      type         = "UserAssigned"
      identity_ids = [azurerm_user_assigned_identity.bd[0].id]
    }
  }

  dynamic "customer_managed_key" {
    for_each = var.cmk_habilitado ? [1] : []
    content {
      key_vault_key_id                  = azurerm_key_vault_key.cmk[0].id
      primary_user_assigned_identity_id = azurerm_user_assigned_identity.bd[0].id
    }
  }

  tags = local.etiquetas

  depends_on = [
    azurerm_private_dns_zone_virtual_network_link.postgres,
    time_sleep.rbac_cmk, # la identidad debe poder leer la clave antes de crear el servidor
  ]

  lifecycle {
    # Azure puede mover la zona en un failover; no queremos que Terraform lo "corrija".
    ignore_changes = [zone]
  }
}

# Base de datos que usa la API (DB_NAME=citas).
resource "azurerm_postgresql_flexible_server_database" "citas" {
  name      = "citas"
  server_id = azurerm_postgresql_flexible_server.bd.id
  charset   = "UTF8"
  collation = "en_US.utf8"
}

# ---------- Recursos de la CMK (solo con cmk_habilitado = true) ----------

# Identidad con la que PostgreSQL lee la clave.
resource "azurerm_user_assigned_identity" "bd" {
  count               = var.cmk_habilitado ? 1 : 0
  name                = "id-psql-${local.prefijo}"
  resource_group_name = azurerm_resource_group.rg.name
  location            = azurerm_resource_group.rg.location
  tags                = local.etiquetas
}

resource "azurerm_key_vault_key" "cmk" {
  count        = var.cmk_habilitado ? 1 : 0
  name         = "cmk-postgres"
  key_vault_id = azurerm_key_vault.kv.id
  key_type     = "RSA"
  key_size     = 2048
  key_opts     = ["wrapKey", "unwrapKey"]
  tags         = local.etiquetas

  depends_on = [time_sleep.rbac_kv]
}

resource "azurerm_role_assignment" "bd_cmk" {
  count                = var.cmk_habilitado ? 1 : 0
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_user_assigned_identity.bd[0].principal_id
}

# Los permisos de Azure tardan en propagarse; sin esta espera el servidor falla al leer la clave.
resource "time_sleep" "rbac_cmk" {
  create_duration = var.cmk_habilitado ? "60s" : "0s"
  depends_on      = [azurerm_role_assignment.bd_cmk]
}

# ---------- Secretos de Key Vault dentro del clúster (bloque 2) ----------
# Ideal: add-on de Key Vault de AKS (se activa en main.tf con usar_identidad_administrada = true).
# Con la limitación L1: Secrets Store CSI Driver + proveedor de Azure instalados con Helm,
# autenticados con el service principal del clúster.
#
# El SecretProviderClass y el Job de verificación NO se crean aquí: son recursos de un CRD que
# no existe hasta que se instala el chart, y Terraform no puede planificarlos antes.
# Se generan como texto (outputs manifiesto_*) y el workflow los aplica con kubectl.

resource "kubernetes_namespace_v1" "app" {
  metadata {
    name   = var.namespace_app
    labels = local.etiquetas
  }

  # En destroy se borra primero el namespace (y sus pods con el volumen montado) y después el
  # driver; al revés, los pods no pueden desmontar el volumen y el namespace queda colgado.
  depends_on = [helm_release.csi_kv]
}

resource "helm_release" "csi_kv" {
  count      = var.usar_identidad_administrada ? 0 : 1
  name       = "csi-secrets-store-azure"
  repository = "https://azure.github.io/secrets-store-csi-driver-provider-azure/charts"
  chart      = "csi-secrets-store-provider-azure"
  version    = var.version_chart_csi
  namespace  = "kube-system"
  atomic     = true
  timeout    = 600

  # El chart incluye el driver genérico (secrets-store-csi-driver) como dependencia.
  # Rotación: si el secreto cambia en Key Vault, el archivo del pod se actualiza solo.
  set {
    name  = "secrets-store-csi-driver.enableSecretRotation"
    value = "true"
  }
  set {
    name  = "secrets-store-csi-driver.rotationPollInterval"
    value = "2m"
  }
  # No se copia el secreto a un Secret de Kubernetes: solo existe como archivo montado.
  set {
    name  = "secrets-store-csi-driver.syncSecret.enabled"
    value = "false"
  }
}

# Credenciales del service principal que el driver usa para entrar a Key Vault
# (modo nodePublishSecretRef). El valor viene de TF_VAR_aks_sp_secret, nunca del repositorio.
resource "kubernetes_secret_v1" "kv_creds" {
  count = var.usar_identidad_administrada ? 0 : 1

  metadata {
    name      = "secrets-store-creds"
    namespace = kubernetes_namespace_v1.app.metadata[0].name
    labels = {
      "secrets-store.csi.k8s.io/used" = "true"
    }
  }

  type = "Opaque"
  data = {
    clientid     = var.aks_sp_client_id
    clientsecret = var.aks_sp_secret
  }
}

locals {
  datos_manifiestos = {
    namespace              = kubernetes_namespace_v1.app.metadata[0].name
    key_vault              = azurerm_key_vault.kv.name
    tenant_id              = data.azurerm_client_config.actual.tenant_id
    identidad_administrada = var.usar_identidad_administrada
    client_id_addon = (var.usar_identidad_administrada
      ? azurerm_kubernetes_cluster.aks.key_vault_secrets_provider[0].secret_identity[0].client_id
    : "")
    bd_host    = azurerm_postgresql_flexible_server.bd.fqdn
    bd_nombre  = azurerm_postgresql_flexible_server_database.citas.name
    bd_usuario = var.usuario_bd
  }
}

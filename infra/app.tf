# ---------- API de citas en el clúster (bloque 3) ----------
# La imagen se construye en el workflow (después del apply), se escanea con Trivy y se sube al ACR.
# Como el tag de la imagen recién se conoce en ese momento, el Deployment no lo crea Terraform:
# Terraform genera el manifiesto con los datos de la infraestructura (output manifiesto_app) y el
# workflow lo aplica con kubectl, igual que los manifiestos del bloque 2.

# La identidad que corre Terraform (el service principal de GitHub Actions, o tu usuario en la
# opción B) sube la imagen al ACR. Solo push/pull de imágenes, sin usuario administrador.
resource "azurerm_role_assignment" "terraform_acrpush" {
  scope                = azurerm_container_registry.acr.id
  role_definition_name = "AcrPush"
  principal_id         = data.azurerm_client_config.actual.object_id
}

locals {
  datos_app = merge(local.datos_manifiestos, {
    acr             = azurerm_container_registry.acr.login_server
    replicas_min    = var.replicas_min
    replicas_max    = var.replicas_max
    cpu_objetivo    = var.cpu_objetivo_hpa
    cpu_request     = var.recursos_api.cpu_request
    cpu_limite      = var.recursos_api.cpu_limite
    memoria_request = var.recursos_api.memoria_request
    memoria_limite  = var.recursos_api.memoria_limite
    mascarar_datos  = var.mascarar_datos ? "true" : "false"
    etiquetas       = join(",", [for k, v in local.etiquetas : "${k}=${v}"])
  })
}

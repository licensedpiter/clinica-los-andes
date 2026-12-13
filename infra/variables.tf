variable "entorno" {
  description = "pruebas o produccion"
  type        = string
  validation {
    condition     = contains(["pruebas", "produccion"], var.entorno)
    error_message = "entorno debe ser 'pruebas' o 'produccion'."
  }
}

variable "ubicacion" {
  description = "Región permitida por la suscripción y con zonas de disponibilidad"
  type        = string
}

variable "zonas" {
  description = "Zonas de disponibilidad para los nodos"
  type        = list(string)
  default     = ["1", "2"]
}

variable "tamano_nodo" {
  description = "Tamaño de VM de los nodos (2 vCPU: 2 nodos = 4 vCPU, la cuota de Azure for Students)"
  type        = string
  default     = "Standard_B2s_v2"
}

variable "cantidad_nodos" {
  type    = number
  default = 2
}

variable "centro_costo" {
  type    = string
  default = "clinica-los-andes"
}

variable "propietario" {
  type    = string
  default = "grupo-aas8501"
}

# ---------- Identidad del clúster (ver docs/limitaciones.md, L1) ----------
variable "usar_identidad_administrada" {
  description = "true: identidad administrada (lo ideal). false: service principal, porque el directorio de la UDI no tiene cupo"
  type        = bool
  default     = false
}

variable "aks_sp_client_id" {
  description = "appId del service principal (solo si usar_identidad_administrada = false). Se pasa como TF_VAR_aks_sp_client_id"
  type        = string
  default     = null
}

variable "aks_sp_secret" {
  description = "Secreto del service principal. Nunca en el repositorio: se pasa como TF_VAR_aks_sp_secret"
  type        = string
  default     = null
  sensitive   = true
}

variable "aks_sp_object_id" {
  description = "Object ID del service principal, para darle AcrPull. Se pasa como TF_VAR_aks_sp_object_id"
  type        = string
  default     = null
}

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
  default     = "Standard_B2s"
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

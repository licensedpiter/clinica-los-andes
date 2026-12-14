variable "ubicacion" {
  description = "Región del estado remoto (lo usa el workflow); esta capa no crea recursos regionales"
  type        = string
}

variable "etiquetas_obligatorias" {
  type    = list(string)
  default = ["centro_costo", "entorno", "propietario"]
}

variable "presupuesto_habilitado" {
  description = "Crear el presupuesto mensual (algunas ofertas de estudiante no admiten Cost Management)"
  type        = bool
  default     = true
}

variable "presupuesto_mensual_usd" {
  description = "Tope mensual de gasto vigilado (el crédito de Azure for Students es de 100 USD en total)"
  type        = number
  default     = 30
}

variable "presupuesto_inicio" {
  description = "Primer día del mes en que empieza el presupuesto"
  type        = string
  default     = "2026-12-01T00:00:00Z"
}

variable "avisos_presupuesto" {
  type = list(object({ porcentaje = number, tipo = string }))
  default = [
    { porcentaje = 50, tipo = "Actual" },
    { porcentaje = 80, tipo = "Actual" },
    { porcentaje = 100, tipo = "Actual" },
    { porcentaje = 100, tipo = "Forecasted" },
  ]
}

variable "correos_alertas" {
  description = "Correos que reciben los avisos del presupuesto (TF_VAR_correos_alertas)"
  type        = list(string)
  default     = []
}

variable "integrantes" {
  description = "Integrantes del grupo: object_id de su cuenta y roles a nivel de suscripción"
  type = map(object({
    object_id = string
    roles     = list(string)
  }))
  default = {}
}

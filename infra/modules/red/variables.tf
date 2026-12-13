variable "prefijo" {
  description = "Prefijo para los nombres (p. ej. clinica-prod)"
  type        = string
}

variable "ubicacion" {
  type = string
}

variable "grupo_recursos" {
  type = string
}

variable "espacio_vnet" {
  type    = string
  default = "10.20.0.0/16"
}

variable "prefijo_subred_aks" {
  type    = string
  default = "10.20.1.0/24"
}

variable "prefijo_subred_db" {
  type    = string
  default = "10.20.2.0/24"
}

variable "etiquetas" {
  type = map(string)
}

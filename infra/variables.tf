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

# ---------- Base de datos (bloque 2) ----------
variable "version_postgres" {
  type    = string
  default = "16"
}

variable "sku_bd" {
  description = "Tamaño del servidor. Burstable B1ms: el más barato (1 vCore, 2 GB); no admite alta disponibilidad"
  type        = string
  default     = "B_Standard_B1ms"
}

variable "almacenamiento_bd_mb" {
  type    = number
  default = 32768
}

variable "zona_bd" {
  description = "Zona del servidor PostgreSQL. null = Azure elige la zona con capacidad (ver docs/limitaciones.md, L3)"
  type        = string
  default     = null
}

variable "retencion_respaldos_dias" {
  type    = number
  default = 7
}

variable "usuario_bd" {
  description = "Usuario administrador de PostgreSQL (la API usa DB_USER=clinica)"
  type        = string
  default     = "clinica"
}

variable "cmk_habilitado" {
  description = "Cifrar PostgreSQL con clave propia de Key Vault. Requiere identidad administrada (L1): false en la UDI. Solo se puede elegir al CREAR el servidor"
  type        = bool
  default     = false
}

# ---------- Key Vault y secretos en el clúster (bloque 2) ----------
variable "ips_permitidas" {
  description = "IP públicas que pueden administrar el Key Vault (el runner de GitHub o tu PC). Se pasa como TF_VAR_ips_permitidas='[\"1.2.3.4\"]'"
  type        = list(string)
  default     = []
}

variable "namespace_app" {
  description = "Namespace de Kubernetes de la API de citas"
  type        = string
  default     = "clinica"
}

variable "version_chart_csi" {
  description = "Versión del chart csi-secrets-store-provider-azure (null = la última)"
  type        = string
  default     = null
}

# ---------- API de citas (bloque 3) ----------
variable "replicas_min" {
  description = "Réplicas mínimas de la API (al menos 2: una por zona)"
  type        = number
  default     = 2
  validation {
    condition     = var.replicas_min >= 2
    error_message = "Se necesitan al menos 2 réplicas para tener una en cada zona."
  }
}

variable "replicas_max" {
  description = "Réplicas máximas del HPA (6 x 150m de CPU entran en 2 nodos de 2 vCPU)"
  type        = number
  default     = 6
}

variable "cpu_objetivo_hpa" {
  description = "% de uso de CPU (sobre el request) a partir del cual el HPA agrega réplicas"
  type        = number
  default     = 60
}

variable "recursos_api" {
  description = "Requests y límites del contenedor de la API"
  type = object({
    cpu_request     = string
    cpu_limite      = string
    memoria_request = string
    memoria_limite  = string
  })
  default = {
    cpu_request     = "150m"
    cpu_limite      = "500m"
    memoria_request = "128Mi"
    memoria_limite  = "256Mi"
  }
}

variable "mascarar_datos" {
  description = "Enmascarar nombre y CI de los pacientes en los logs de la API (MASCARAR_DATOS)"
  type        = bool
  default     = true
}

# ---------- Monitoreo y alertas (bloque 4) ----------
variable "container_insights" {
  description = "true: Container Insights (requiere identidad administrada, L1/L5). false: Fluent Bit + Logs Ingestion API con el service principal"
  type        = bool
  default     = false
}

variable "version_chart_fluent_bit" {
  description = "Versión del chart fluent/fluent-bit (null = la última)"
  type        = string
  default     = null
}

variable "correos_alertas" {
  description = "Correos que reciben las alertas. Se pasa como TF_VAR_correos_alertas='[\"a@b.com\"]'"
  type        = list(string)
  default     = []
}

variable "cuota_diaria_logs_gb" {
  description = "Tope diario de ingesta de Log Analytics (control de costos)"
  type        = number
  default     = 1
}

variable "slo_disponibilidad_pct" {
  type    = number
  default = 99.5
}

variable "umbral_errores_pct" {
  type    = number
  default = 5
}

variable "umbral_p95_ms" {
  type    = number
  default = 500
}

# ---------- Gobernanza (bloque 5) ----------
variable "politica_etiquetas" {
  description = "Asignar al grupo de la plataforma la política que exige etiquetas (requiere aplicar antes infra/base)"
  type        = bool
  default     = true
}

variable "nombre_servidor_bd" {
  description = "Nombre del servidor PostgreSQL. null = el generado. Se usa para adoptar un servidor restaurado (docs/recuperacion.md)"
  type        = string
  default     = null
}

# ---------- Capa base: gobernanza de la suscripción (bloque 5: requisitos 6 y 13) ----------
# A diferencia de infra/ (la plataforma, que se crea y destruye en cada sesión), esta capa se
# aplica una vez y se mantiene: los accesos del equipo, el presupuesto mensual y la definición
# de la política de etiquetas deben existir aunque la plataforma esté apagada.

terraform {
  required_version = ">= 1.6"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
  backend "azurerm" {}
}

provider "azurerm" {
  features {}
}

data "azurerm_subscription" "actual" {}

# ---------- Política: no se crean recursos sin etiquetas (requisito 13) ----------
# Efecto Deny: no necesita identidad administrada (las políticas Modify sí, y L1 lo impide).
# Mode Indexed: solo evalúa recursos que admiten etiquetas.
resource "azurerm_policy_definition" "etiquetas" {
  name         = "exigir-etiquetas-clinica"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "Clínica Los Andes: exigir etiquetas centro_costo, entorno y propietario"
  description  = "Rechaza la creación de recursos a los que les falte alguna de las etiquetas obligatorias."

  metadata = jsonencode({ category = "Tags", version = "1.0.0" })

  parameters = jsonencode({
    efecto = {
      type          = "String"
      allowedValues = ["Deny", "Audit", "Disabled"]
      defaultValue  = "Deny"
      metadata      = { displayName = "Efecto" }
    }
  })

  policy_rule = jsonencode({
    if = {
      anyOf = [for etiqueta in var.etiquetas_obligatorias : {
        field  = "tags['${etiqueta}']"
        exists = "false"
      }]
    }
    then = { effect = "[parameters('efecto')]" }
  })
}

# ---------- Presupuesto mensual con avisos (requisito 13) ----------
resource "azurerm_consumption_budget_subscription" "mensual" {
  count           = var.presupuesto_habilitado ? 1 : 0
  name            = "presupuesto-clinica-los-andes"
  subscription_id = data.azurerm_subscription.actual.id
  amount          = var.presupuesto_mensual_usd
  time_grain      = "Monthly"

  time_period {
    start_date = var.presupuesto_inicio
  }

  dynamic "notification" {
    for_each = var.avisos_presupuesto
    content {
      enabled        = true
      threshold      = notification.value.porcentaje
      threshold_type = notification.value.tipo # Actual = gastado, Forecasted = proyectado a fin de mes
      operator       = "GreaterThanOrEqualTo"
      contact_emails = var.correos_alertas
      contact_roles  = ["Owner"]
    }
  }
}

# ---------- Accesos del equipo (requisito 6) ----------
# Cada integrante entra con su propia cuenta de la UDI. El dueño de la suscripción ya es
# Owner (Azure for Students) y no se gestiona aquí. Ver docs/accesos.md.
locals {
  asignaciones = merge([
    for nombre, integrante in var.integrantes : {
      for rol in integrante.roles : "${nombre} · ${rol}" => {
        principal = integrante.object_id
        rol       = rol
      }
    }
  ]...)
}

resource "azurerm_role_assignment" "integrantes" {
  for_each             = local.asignaciones
  scope                = data.azurerm_subscription.actual.id
  role_definition_name = each.value.rol
  principal_id         = each.value.principal
  principal_type       = "User"
  description          = "AAS8501 · ${each.key}"
}

output "asignaciones" {
  value = { for k, v in azurerm_role_assignment.integrantes : k => v.role_definition_name }
}

output "politica_etiquetas_id" {
  value = azurerm_policy_definition.etiquetas.id
}

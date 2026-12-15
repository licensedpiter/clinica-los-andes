ubicacion               = "chilecentral"
presupuesto_mensual_usd = 30

# Object ID de cada cuenta: az ad user show --id <correo@udivirtual.com.bo> --query id -o tsv
# Roles y justificación en docs/accesos.md. El dueño de la suscripción ya es Owner.
integrantes = {
  # Axel Soto (azuregenerico, 5503a7e4-...) es Owner de esta suscripción como titular y no se gestiona aquí.
  "Iesai Rojas" = {
    object_id = "8860390d-d040-4c70-84cf-5344ec1c666f"
    roles     = ["Contributor"]
  }
}

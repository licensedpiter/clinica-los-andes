# Gobernanza y accesos (requisitos 6 y 13)

## Dos capas de Terraform

| Capa | Carpeta | Ciclo de vida | Contenido |
|---|---|---|---|
| **base** | `infra/base` | Se aplica una vez y se mantiene | Accesos del equipo (RBAC), presupuesto mensual, definición de la política de etiquetas |
| **plataforma** | `infra` | Se crea y destruye en cada sesión | Red, AKS, ACR, PostgreSQL, Key Vault, monitoreo, asignación de la política al grupo |

Los accesos y el presupuesto no pueden depender de que la plataforma esté encendida: si se borraran
con cada `destroy`, el equipo perdería el acceso y el presupuesto se reiniciaría.
Orden: primero `capa = base` (`apply`), después `capa = plataforma`.

## Etiquetas (requisito 13)

| Etiqueta | Valor | Para qué |
|---|---|---|
| `centro_costo` | `clinica-los-andes` | Atribuir el gasto al cliente |
| `entorno` | `produccion` / `pruebas` / `compartido` | Separar costos por entorno |
| `propietario` | `grupo-aas8501` | Saber a quién preguntar antes de borrar |

- Todos los recursos de Terraform reciben `local.etiquetas` (`infra/main.tf`).
- Los recursos que crea AKS en su grupo `MC_*` heredan las etiquetas del clúster; la IP pública
  del Service las recibe con la anotación `service.beta.kubernetes.io/azure-pip-tags`.
- El grupo del estado (`rg-tfstate`) se etiqueta en `scripts/crear-backend.sh` (`entorno=compartido`).
- Después de cada `apply`, el workflow lista los recursos sin alguna etiqueta obligatoria en el grupo
  de la plataforma y en el de AKS (paso *Demostrar la política de etiquetas y revisar etiquetas*).

## Política que impide crear recursos sin etiqueta (requisito 13)

- Definición propia `exigir-etiquetas-clinica` (`infra/base/main.tf`): si falta `centro_costo`,
  `entorno` o `propietario`, efecto **Deny**.
- Se asigna al grupo de la plataforma (`infra/gobernanza.tf`), no a toda la suscripción, porque Azure
  crea por su cuenta grupos sin etiquetas (`MC_*` de AKS, `NetworkWatcherRG`) que la política rompería.
- Se usa **Deny** y no **Modify** (agregar la etiqueta automáticamente): Modify necesita una identidad
  administrada, que el directorio de la UDI no permite crear (limitación L1).
- **Evidencia:** en cada `apply` el workflow intenta crear una IP pública sin etiquetas y muestra el
  rechazo `RequestDisallowedByPolicy`.

## Presupuesto mensual con avisos (requisito 13)

`azurerm_consumption_budget_subscription` en `infra/base/main.tf`:

| Aviso | Tipo | Correo |
|---|---|---|
| 50 % | Gasto real | `CORREOS_ALERTAS` + Owner |
| 80 % | Gasto real | `CORREOS_ALERTAS` + Owner |
| 100 % | Gasto real | `CORREOS_ALERTAS` + Owner |
| 100 % | Proyección a fin de mes | `CORREOS_ALERTAS` + Owner |

Monto: 30 USD por mes (el crédito total es de 100 USD para todo el proyecto).

## Accesos del equipo (requisito 6)

Cada integrante entra con su cuenta `@udivirtual.com.bo`. Roles a nivel de suscripción, definidos en
`infra/base/base.tfvars` (variable `integrantes`).

| Quién | Cuenta (object ID) | Rol en la suscripción del proyecto (`57cedcd8…`) | Justificación |
|---|---|---|---|
| Axel Soto | azuregenerico UDI (`5503a7e4-…`) | **Owner** | Titular de la suscripción (Azure for Students); único propietario |
| Iesai Rojas | azuregenerico UDI (`8860390d-…`) | **Contributor** (desde `infra/base/base.tfvars`) | Opera la plataforma; no puede dar accesos a otros |
| `gh-clinica-los-andes` (GitHub Actions) | Service principal (`a7ed1139-…`) | Contributor + User Access Administrator + Resource Policy Contributor | Despliega con Terraform, asigna los roles que la plataforma necesita y la política |

En la primera suscripción (`8e8843ac…`), Iesai Rojas es Owner como titular. El docente no usa Azure:
revisa el repositorio en GitHub (colaborador) y la plataforma en la defensa.

**Riesgo pendiente:** *User Access Administrator* permite al service principal asignar cualquier rol.
Lo correcto sería *Role Based Access Control Administrator* con una condición que solo permita asignar
`AcrPull`, `AcrPush` y los roles de Key Vault. Se deja como mejora.

**Evidencia:** captura de *Suscripción → Control de acceso (IAM) → Asignaciones de roles*, comparada con
esta tabla, y la salida `asignaciones` del `apply` de la capa base.

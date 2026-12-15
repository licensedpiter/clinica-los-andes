# Plataforma de citas · Clínica Los Andes (AAS8501 · Caso B)

> Proyecto desarrollado con asistencia de IA (Claude). Las decisiones, pruebas en Azure y capturas fueron revisadas y realizadas por el equipo.

API de citas de la Clínica Los Andes desplegada en Azure con Terraform: AKS en dos zonas, PostgreSQL
privado, secretos en Key Vault, monitoreo con alertas por correo y gobernanza de costos y etiquetas.

| Bloque | Contenido | Estado |
|---|---|---|
| 1 | Red (VNet, subredes, NSG), AKS con 2 nodos en zonas distintas, ACR sin usuario administrador | ✅ Probado |
| 2 | PostgreSQL Flexible privado, Key Vault con RBAC y firewall, contraseña montada en el pod | ✅ Probado |
| 3 | Imagen construida y escaneada con Trivy, API con réplicas por zona, sondas, PDB, HPA y Service público | ✅ Probado |
| 4 | Log Analytics, Fluent Bit, tablero (workbook), 4 alertas por correo, consulta de datos personales | ✅ Probado |
| 5 | Capa base: política de etiquetas, presupuesto mensual, accesos del equipo | ✅ Probado |
| 6 | Recuperación ante desastres: restauración a un punto en el tiempo (RTO 8 min, RPO 1 min) | ✅ Probado |

Región actual: **`chilecentral`** · nodos `Standard_B2s_v2` · PostgreSQL `GP_Standard_D2ds_v5` (ver L2 y L3).

## Estructura

```
app/                         API de citas (no se modifica)
scripts/
  trafico.sh                 Generador de tráfico (consultas y citas)
  crear-backend.sh           Registra proveedores y crea la cuenta del estado de Terraform
infra/                       Capa PLATAFORMA (se crea y se destruye en cada sesión)
  modules/red/               Módulo propio: VNet, subredes y NSG
  env/pruebas.tfvars         Variables del entorno de pruebas
  env/produccion.tfvars      Variables del entorno de producción
  main.tf                    Grupo de recursos, ACR, AKS
  basedatos.tf               PostgreSQL Flexible privado, zona DNS privada, CMK (desactivada, L1)
  keyvault.tf                Key Vault, permisos RBAC, secreto db-password
  secretos-aks.tf            CSI driver de secretos (Helm), namespace de la API
  app.tf                     Permiso AcrPush y datos del manifiesto de la API
  monitoreo.tf               Log Analytics, alertas de logs, consulta guardada, tablero
  monitoreo-fluentbit.tf     Fluent Bit + Logs Ingestion API, alertas de nodos y pods (L5)
  gobernanza.tf              Asignación de la política de etiquetas al grupo
  plantillas/                Manifiestos de Kubernetes que aplica el workflow
  base/                      Capa BASE (se aplica una vez): política, presupuesto, accesos
.github/workflows/
  terraform.yml              plan / apply / destroy de cada capa
  pruebas.yml                Pruebas sobre la plataforma desplegada
docs/
  limitaciones.md            Limitaciones encontradas (L1 a L5), evidencia y alternativas
  gobernanza.md              Etiquetas, política, presupuesto y tabla de accesos
  recuperacion.md            Plan de recuperación y resultado de la prueba
```

## Limitaciones

Detalle y evidencia en [docs/limitaciones.md](docs/limitaciones.md).

| | Limitación | Alternativa aplicada |
|---|---|---|
| L1 | El directorio de la UDI no tiene cupo para identidades administradas | AKS con service principal; CMK de PostgreSQL desactivada |
| L2 | Pocas regiones permitidas con zonas para VMs de 2 vCPU | Se usa la región permitida con zonas (`chilecentral`) |
| L3 | Azure sin capacidad para PostgreSQL Burstable | Otra suscripción y PostgreSQL General Purpose |
| L4 | La solución ContainerInsights quedaba sin etiquetas | Excepción documentada |
| L5 | El agente de monitoreo de AKS no envía datos con service principal | Fluent Bit + Logs Ingestion API; alertas de nodos y pods con métricas |

## Preparación (una sola vez)

Estos pasos se hacen a mano porque son los que permiten que todo lo demás se cree con código
(justificado en el documento técnico):

1. **Service principal** `gh-clinica-los-andes` con los roles `Contributor`, `User Access Administrator`
   y `Resource Policy Contributor` sobre la suscripción.
2. **Credenciales federadas (OIDC)** del service principal para la rama `main` de este repositorio
   (`repo:licensedpiter/clinica-los-andes:ref:refs/heads/main` y el formato con IDs
   `repo:licensedpiter@285796663/clinica-los-andes@1494828277:ref:refs/heads/main`).
3. **Secreto del service principal** (solo por L1): `az ad app credential reset --id <appId> --append --display-name aks --years 1`.
4. En GitHub (*Settings → Secrets and variables → Actions*):

   | Tipo | Nombre | Valor |
   |---|---|---|
   | Secret | `AZURE_CLIENT_ID` | appId del service principal |
   | Secret | `AZURE_TENANT_ID` | Directorio |
   | Secret | `AZURE_SUBSCRIPTION_ID` | Suscripción del proyecto |
   | Secret | `AKS_SP_SECRET` | Secreto del paso 3 |
   | Secret | `AKS_SP_OBJECT_ID` | `az ad sp show --id <appId> --query id -o tsv` |
   | Variable | `CORREOS_ALERTAS` | Correos de las alertas, p. ej. `["a@udivirtual.com.bo","b@gmail.com"]` |

## Opción A: desde GitHub Actions (uso diario)

`Actions → terraform → Run workflow`, elegir **acción**, **capa** y **entorno**. GitHub entra a Azure con
OIDC, sin contraseñas guardadas.

1. **Capa base** (`capa = base`, `apply`), solo la primera vez o si cambia algo: crea la política de
   etiquetas, el presupuesto mensual y los accesos del equipo.
2. **Plataforma** (`capa = plataforma`):
   - `plan`: muestra las regiones permitidas, las zonas por tamaño de VM y los tamaños de PostgreSQL de
     la suscripción, y lo que va a crear.
   - `apply` (~25 min): construye la imagen y la escanea con Trivy (se detiene si hay `CRITICAL` con
     parche), crea la infraestructura, verifica nodos y zonas, comprueba el secreto y la conexión privada
     a PostgreSQL con TLS, sube la imagen al ACR, despliega la API, la prueba desde Internet y demuestra
     la política de etiquetas. La URL de la API queda en el resumen del run.
   - `destroy`: borra antes los servidores restaurados en pruebas y después toda la plataforma.

No se usa `aquasecurity/trivy-action`: en marzo de 2026 sus tags se reemplazaron por malware que robaba
secretos del pipeline (CVE-2026-33634), y este job tiene acceso a Azure.

### Pruebas (`Actions → pruebas → Run workflow`)

Con la plataforma desplegada. Cada prueba corre `trafico.sh` de fondo y muestra la disponibilidad.

| Prueba | Requisito | Qué hace |
|---|---|---|
| `resiliencia` | 7 | Borra un pod, vacía un nodo y publica una versión nueva, con tráfico |
| `autoescalado` | 8 | 60 clientes en paralelo durante 6 min y sigue al HPA |
| `alerta-errores` | 10 | Activa `ERROR_RATE=0.3` durante N minutos y lista las alertas disparadas |
| `consultas-monitoreo` | 10, 11 | Disponibilidad, p95, datos personales, ingesta, alertas y correos |
| `restauracion` | 12 | Borra las citas, restaura PostgreSQL a 1 min antes, reconecta la API, mide RTO y RPO |
| `trafico` | — | Tráfico de fondo durante N minutos (antes de la defensa: al menos 60) |
| `diagnostico-monitoreo` | — | Estado de Fluent Bit y del agente de monitoreo |
| `cupo-identidad` | — | Comprueba si el directorio ya permite crear identidades administradas (L1) |
| `evidencias` | 2, 3, 4, 5, 13 | Subredes y reglas de NSG, `adminUserEnabled` del ACR, DNS de la base desde Internet, secretos (solo nombres) y roles del Key Vault, SecretProviderClass y presupuesto |
| `defender` | 9 | Recomendaciones de Defender for Cloud (iniciativa ASC Default) en el grupo de recursos; pide un escaneo nuevo |
| `correo` | 10 | Vuelve a agregar los correos al grupo de acciones (Azure reenvía el aviso de suscripción); el correo de prueba no funciona en suscripciones gratuitas (L6) |
| `gasto` | 13 | Gasto real por suscripción y servicio (Cost Management) |
| `accesos` | 6 | Asignaciones de roles por suscripción |
| `precios` | 13, 14 | Precios de lista en la región (Azure Retail Prices API) |

## Opción B: desde una computadora (prueba de reproducibilidad)

Requisitos: Azure CLI, Terraform >= 1.6, kubectl (`az aks install-cli`), Docker, jq, y Git Bash, WSL o Linux.
Si la suscripción es nueva y del directorio de la UDI, primero hacer la *Preparación* (roles del service
principal en esa suscripción, puntos 1 y 3).

```bash
git clone https://github.com/licensedpiter/clinica-los-andes && cd clinica-los-andes
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)

# Por L1: datos del service principal del clúster
export TF_VAR_aks_sp_client_id=<appId> TF_VAR_aks_sp_object_id=<objectId> TF_VAR_aks_sp_secret=<secreto>
export TF_VAR_correos_alertas='["correo@udivirtual.com.bo"]'
# El Key Vault tiene el firewall cerrado: permitir la IP pública de esta computadora
export TF_VAR_ips_permitidas="[\"$(curl -s https://api.ipify.org)\"]"

# Revisar en infra/env/produccion.tfvars que "ubicacion" sea una región permitida con zonas
REGION=$(grep -E '^ubicacion' infra/env/produccion.tfvars | cut -d'"' -f2)
eval "$(./scripts/crear-backend.sh "$REGION")"      # registra proveedores y define SA=...
init() { terraform init -reconfigure -backend-config="resource_group_name=rg-tfstate" \
  -backend-config="storage_account_name=$SA" -backend-config="container_name=tfstate" -backend-config="key=$1"; }

# 1) Capa base
cd infra/base && init clinica-base.tfstate && terraform apply -var-file=base.tfvars && cd ..

# 2) Plataforma
init clinica-produccion.tfstate
terraform apply -var-file=env/produccion.tfvars
$(terraform output -raw comando_credenciales)
kubectl get nodes -L topology.kubernetes.io/zone          # 2 nodos en zonas distintas

# 3) Secreto y conexión privada a PostgreSQL
terraform output -raw manifiesto_secretos | kubectl apply -f -
terraform output -raw manifiesto_verificacion | kubectl apply -f -
kubectl -n clinica wait --for=condition=complete job/verificar-bd --timeout=300s
kubectl -n clinica logs job/verificar-bd

# 4) Imagen, escaneo, push y despliegue de la API
TAG=$(git rev-parse --short=7 HEAD)
docker build -t citas-api:$TAG ../app
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock ghcr.io/aquasecurity/trivy:0.76.1 \
  image --scanners vuln --severity CRITICAL --ignore-unfixed --exit-code 1 citas-api:$TAG
ACR=$(terraform output -raw acr_servidor)
az acr login --name "$(terraform output -raw acr_nombre)"
docker tag citas-api:$TAG $ACR/citas-api:$TAG && docker push $ACR/citas-api:$TAG
terraform output -raw manifiesto_app | sed "s/__TAG__/$TAG/g" | kubectl apply -f -
kubectl -n clinica rollout status deployment/api-citas
IP=$(kubectl -n clinica get svc api-citas -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
curl http://$IP/ready                                     # la API responde
```

Si el Key Vault ya existe y la IP cambió, `plan` da 403 al leer el secreto. Agregar la IP antes:
`az keyvault network-rule add -n <key_vault_nombre> --ip-address <IP>`.

## La API en el clúster

Manifiesto: `infra/plantillas/api-citas.yaml.tftpl` (los valores salen de `infra/variables.tf`).

| Elemento | Configuración |
|---|---|
| Réplicas | Mínimo 2, repartidas por zona (`DoNotSchedule`) y por nodo; cada versión se reparte por separado (`matchLabelKeys`) |
| Actualización | `RollingUpdate` con `maxUnavailable: 0`, `maxSurge: 1` y `preStop` de 5 s: sin cortes al desplegar |
| Sondas | `startupProbe` y `livenessProbe` en `/health` (solo el proceso); `readinessProbe` en `/ready` (exige PostgreSQL) |
| Recursos | Requests 150m CPU / 128Mi; límites 500m CPU / 256Mi |
| PDB | `minAvailable: 1` |
| HPA | 2 a 6 réplicas, objetivo 60 % de CPU |
| Entrada | Service `LoadBalancer` (balanceador estándar de Azure), puerto 80 → 8080, IP pública con etiquetas |
| Seguridad | Usuario 10001 sin root, sistema de archivos de solo lectura, sin capacidades, sin token de Kubernetes |
| Datos | `MASCARAR_DATOS=true`: nombre y CI enmascarados en los logs. Contraseña en `/mnt/secretos/db-password` |

Comandos útiles en la defensa:

```bash
./scripts/trafico.sh $IP 5                                   # tráfico continuo; Ctrl+C muestra la disponibilidad
kubectl -n clinica get hpa api-citas -w                      # el HPA agrega réplicas con la carga
kubectl -n clinica get pods -o wide -w                       # réplicas, nodos y reinicios
kubectl -n clinica logs -l app=api-citas | grep cita_creada  # paciente y ci enmascarados
kubectl -n clinica rollout restart deployment/api-citas      # vuelve a repartir las réplicas por zona
```

## Destruir (al final de cada sesión)

Desde GitHub: `terraform`, `acción = destroy`, `capa = plataforma`. Desde una computadora:

```bash
cd infra
az postgres flexible-server list -g rg-clinica-produccion --query "[?contains(name,'-rest-')].name" -o tsv |
  xargs -r -I{} az postgres flexible-server delete -g rg-clinica-produccion -n {} --yes   # restaurados en pruebas
terraform destroy -var-file=env/produccion.tfvars
```

Quedan, a propósito: el grupo `rg-tfstate` (estado de Terraform, centavos al mes) y la capa base
(presupuesto, política y accesos, sin costo).

## Cambio de suscripción

Si la suscripción no sirve (por ejemplo, Azure sin capacidad, L3), el proyecto se mueve a la de otro
integrante sin tocar el código:

1. Si la nueva suscripción está en el mismo directorio (UDI), se reutiliza el service principal (no
   consume cupo del directorio, L1). El dueño de la nueva suscripción le da los tres roles de la
   *Preparación*.
2. En GitHub se cambia el secreto `AZURE_SUBSCRIPTION_ID`. Los demás no cambian.
3. `plan` de la plataforma: muestra regiones, zonas y tamaños de PostgreSQL de la nueva suscripción. Si
   hace falta, se cambia `ubicacion` (y `sku_bd`) en los `.tfvars` y `ubicacion` en `infra/base/base.tfvars`.
4. `apply` de la capa `base` y después `apply` de la plataforma. Los proveedores de Azure y el estado
   remoto se crean solos en la nueva suscripción (`scripts/crear-backend.sh`).

# Plataforma de citas · Clínica Los Andes (AAS8501 · Caso B)

Infraestructura en Azure creada con Terraform. Estado del proyecto: **bloque 3 (imagen escaneada en el ACR y API desplegada en AKS)**.

| Bloque | Contenido |
|---|---|
| 1 | Red (VNet, subredes, NSG), AKS en 2 zonas, ACR sin usuario administrador |
| 2 | PostgreSQL Flexible privado en `snet-db`, Key Vault con RBAC y firewall, contraseña montada en el pod (`/mnt/secretos/db-password`) |
| 3 | Imagen construida y escaneada con Trivy en el pipeline y subida al ACR; API con réplicas en 2 zonas, sondas, recursos, PDB, HPA, Service LoadBalancer y `MASCARAR_DATOS=true` |

## Estructura

```
app/                      API de citas (no se modifica)
scripts/trafico.sh        Generador de tráfico
scripts/crear-backend.sh  Crea la cuenta de almacenamiento del estado de Terraform
infra/
  modules/red/            Módulo propio: VNet, subredes y NSG
  env/pruebas.tfvars      Variables del entorno de pruebas
  env/produccion.tfvars   Variables del entorno de producción
  main.tf                 Grupo de recursos, ACR, AKS
  basedatos.tf            PostgreSQL Flexible privado, zona DNS privada, CMK (desactivada, L1)
  keyvault.tf             Key Vault, permisos RBAC, secreto db-password
  secretos-aks.tf         CSI driver (Helm), namespace de la API, credenciales del driver
  app.tf                  Permiso AcrPush y datos del manifiesto de la API
  plantillas/             SecretProviderClass, Job de verificación y API de citas (los aplica el workflow)
.github/workflows/        Pipeline: imagen + Trivy, Terraform (plan / apply / destroy), despliegue
```

## Limitaciones

El directorio de la UDI no permite crear identidades administradas. El código usa un service
principal en su lugar y deja la solución ideal detrás de interruptores. Detalle y evidencia en
[docs/limitaciones.md](docs/limitaciones.md).

## Opción A: desde GitHub Actions

`Actions → terraform → Run workflow`, elegir la acción (`plan`, `apply`, `destroy`) y el entorno.
GitHub entra a Azure con OIDC (credencial federada), sin contraseñas guardadas.
Secretos del repositorio: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, y por la
limitación L1 `AKS_SP_SECRET` y `AKS_SP_OBJECT_ID`.

Orden de un `apply`:

1. **Imagen**: `docker build` de `app/` con el tag = SHA corto del commit, y escaneo con Trivy
   (versión fija `0.76.1`, ejecutado con su imagen oficial). El pipeline **se detiene** si hay
   vulnerabilidades `CRITICAL` con parche disponible; las `HIGH` y las que no tienen parche quedan en el
   reporte. El reporte (`trivy.json` y `trivy.txt`) se guarda como artefacto del run y el resumen sale en
   la página del run. Esto pasa antes de tocar Azure, y también en `plan`.
2. **Terraform**: infraestructura de los bloques 1 y 2, más el permiso `AcrPush` para el service principal.
3. **Bloque 2**: `SecretProviderClass` y Job `verificar-bd` (secreto montado y conexión privada a PostgreSQL).
4. **Push**: `az acr login` (token de Azure AD, sin usuario administrador) y `docker push` al ACR.
5. **Despliegue**: `terraform output -raw manifiesto_app` con el tag de la imagen, `kubectl apply`,
   `rollout status`, réplicas por zona, IP pública y prueba de `/ready` desde Internet. La URL queda en el
   resumen del run.

No se usa `aquasecurity/trivy-action`: en marzo de 2026 sus tags se reemplazaron por malware que
robaba secretos del pipeline (CVE-2026-33634), y este job tiene acceso a Azure.

## Opción B: desde una computadora (prueba de reproducibilidad)

Requisitos: Azure CLI, Terraform >= 1.6, kubectl (`az aks install-cli`), Git Bash o Linux/WSL.

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
# Solo en el directorio de la UDI (limitación L1): datos del service principal del clúster
export TF_VAR_aks_sp_client_id=<appId> TF_VAR_aks_sp_object_id=<objectId> TF_VAR_aks_sp_secret=<secreto>
# El Key Vault tiene el firewall cerrado: permitir la IP pública de esta computadora
export TF_VAR_ips_permitidas="[\"$(curl -s https://api.ipify.org)\"]"
REGION=$(grep -E '^ubicacion' infra/env/produccion.tfvars | cut -d'"' -f2)
eval "$(./scripts/crear-backend.sh "$REGION")"      # define SA=...

cd infra
terraform init \
  -backend-config="resource_group_name=rg-tfstate" \
  -backend-config="storage_account_name=$SA" \
  -backend-config="container_name=tfstate" \
  -backend-config="key=clinica-produccion.tfstate"
terraform apply -var-file=env/produccion.tfvars
$(terraform output -raw comando_credenciales)
kubectl get nodes -L topology.kubernetes.io/zone   # 2 nodos en zonas distintas

# Bloque 2: secreto montado y conexión privada a PostgreSQL
terraform output -raw manifiesto_secretos | kubectl apply -f -
terraform output -raw manifiesto_verificacion | kubectl apply -f -
kubectl -n clinica wait --for=condition=complete job/verificar-bd --timeout=300s
kubectl -n clinica logs job/verificar-bd

# Bloque 3: imagen, escaneo, push y despliegue
cd ../app
TAG=$(git rev-parse --short=7 HEAD)
docker build -t citas-api:$TAG .
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock ghcr.io/aquasecurity/trivy:0.76.1 \
  image --scanners vuln --severity CRITICAL --ignore-unfixed --exit-code 1 citas-api:$TAG
cd ../infra
ACR=$(terraform output -raw acr_servidor)
az acr login --name "$(terraform output -raw acr_nombre)"
docker tag citas-api:$TAG $ACR/citas-api:$TAG && docker push $ACR/citas-api:$TAG
terraform output -raw manifiesto_app | sed "s/__TAG__/$TAG/g" | kubectl apply -f -
kubectl -n clinica rollout status deployment/api-citas
kubectl -n clinica get pods -o wide; kubectl -n clinica get svc api-citas   # EXTERNAL-IP
```

Si el Key Vault ya existe y la IP cambió, `plan` da 403 al leer el secreto. Agregar la IP antes:
`az keyvault network-rule add -n <key_vault_nombre> --ip-address <IP>`.

## La API en el clúster (bloque 3)

Manifiesto: `infra/plantillas/api-citas.yaml.tftpl` (los valores salen de `infra/variables.tf`).

| Elemento | Configuración |
|---|---|
| Réplicas | Mínimo 2. `topologySpreadConstraints` por zona (`DoNotSchedule`): siempre hay réplicas en las zonas 1 y 2 |
| Actualización | `RollingUpdate` con `maxUnavailable: 0`, `maxSurge: 1` y `preStop` de 5 s: sin cortes al desplegar |
| Sondas | `startupProbe` y `livenessProbe` en `/health` (solo el proceso); `readinessProbe` en `/ready` (exige PostgreSQL) |
| Recursos | Requests 150m CPU / 128Mi; límites 500m CPU / 256Mi |
| PDB | `minAvailable: 1` |
| HPA | 2 a 6 réplicas, objetivo 60 % de CPU, baja de a 1 réplica con 120 s de estabilización |
| Entrada | Service `LoadBalancer` (balanceador estándar de Azure), puerto 80 → 8080 |
| Seguridad | Usuario 10001 sin root, sistema de archivos de solo lectura, sin capacidades, sin token de Kubernetes |
| Datos | `MASCARAR_DATOS=true`: nombre y CI del paciente enmascarados en los logs. Contraseña en `/mnt/secretos/db-password` |

Pruebas para la defensa (con `IP=$(kubectl -n clinica get svc api-citas -o jsonpath='{.status.loadBalancer.ingress[0].ip}')`):

```bash
./scripts/trafico.sh $IP 5                                   # tráfico continuo; Ctrl+C muestra la disponibilidad
kubectl -n clinica get hpa api-citas -w                      # el HPA agrega réplicas con la carga
curl -X POST http://$IP/romper                               # la sonda de vida falla: el contenedor se reinicia
curl -X POST "http://$IP/memoria?mb=300"                     # supera el límite: OOMKilled y reinicio
kubectl -n clinica get pods -w                               # ver RESTARTS
kubectl drain <nodo> --ignore-daemonsets --delete-emptydir-data   # el PDB deja al menos 1 réplica
kubectl uncordon <nodo>
kubectl -n clinica logs -l app=api-citas | grep cita_creada  # paciente y ci enmascarados
```

Con el `drain` (o si cae una zona) el nodo deja de contar para el reparto (`nodeTaintsPolicy: Honor`) y
la réplica desalojada se vuelve a crear en la otra zona. Después del `uncordon` las réplicas no se
mueven solas: `kubectl -n clinica rollout restart deployment/api-citas` las vuelve a repartir.

## Destruir (al final de cada sesión)

```bash
cd infra
terraform destroy -var-file=env/produccion.tfvars
```

El grupo `rg-tfstate` (estado de Terraform) no se destruye: cuesta centavos al mes y sin él no se puede volver a destruir la plataforma.

## Cambio de suscripción

Si la suscripción no sirve (por ejemplo, Azure sin capacidad, ver `docs/limitaciones.md` L3), el
proyecto se mueve a la de otro integrante sin tocar el código:

1. Si la nueva suscripción está en el mismo directorio (UDI), se reutiliza el service principal
   `gh-clinica-los-andes` (no consume cupo del directorio, L1). El dueño de la nueva suscripción le da
   los mismos tres roles: `Contributor`, `User Access Administrator` y `Resource Policy Contributor`.
2. En GitHub se cambia el secreto `AZURE_SUBSCRIPTION_ID`. Los demás secretos no cambian.
3. `plan` de la plataforma: el workflow muestra las regiones permitidas, las zonas por tamaño de VM y
   los tamaños de PostgreSQL de la nueva suscripción. Si hace falta, se cambia `ubicacion` en los `.tfvars`.
4. `apply` de la capa `base` y después `apply` de la plataforma. El estado remoto se crea solo en la
   nueva suscripción (`scripts/crear-backend.sh`).

# Plataforma de citas · Clínica Los Andes (AAS8501 · Caso B)

Infraestructura en Azure creada con Terraform. Estado del proyecto: **bloque 2 (PostgreSQL privado + Key Vault + secretos en el clúster)**.

| Bloque | Contenido |
|---|---|
| 1 | Red (VNet, subredes, NSG), AKS en 2 zonas, ACR sin usuario administrador |
| 2 | PostgreSQL Flexible privado en `snet-db`, Key Vault con RBAC y firewall, contraseña montada en el pod (`/mnt/secretos/db-password`) |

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
  plantillas/             SecretProviderClass y Job de verificación (los aplica el workflow)
.github/workflows/        Pipeline de Terraform (plan / apply / destroy)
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

Después del `apply` el workflow aplica el `SecretProviderClass` y ejecuta el Job `verificar-bd`, que
monta la contraseña desde Key Vault, resuelve el nombre del servidor a su IP privada y entra a
PostgreSQL con TLS. El resultado queda en el log del paso *Secreto de Key Vault en el clúster y prueba
de PostgreSQL* (sirve como evidencia).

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
```

Si el Key Vault ya existe y la IP cambió, `plan` da 403 al leer el secreto. Agregar la IP antes:
`az keyvault network-rule add -n <key_vault_nombre> --ip-address <IP>`.

## Cómo monta la API la contraseña

La API lee `DB_PASSWORD_FILE` (por defecto `/mnt/secretos/db-password`). En el Deployment basta con
este volumen, igual al del Job de verificación:

```yaml
      containers:
        - name: api
          env:
            - { name: DB_HOST, value: <terraform output -raw bd_servidor> }
            - { name: DB_NAME, value: citas }
            - { name: DB_USER, value: clinica }
          volumeMounts:
            - { name: secretos, mountPath: /mnt/secretos, readOnly: true }
      volumes:
        - name: secretos
          csi:
            driver: secrets-store.csi.k8s.io
            readOnly: true
            volumeAttributes: { secretProviderClass: kv-clinica }
            nodePublishSecretRef: { name: secrets-store-creds }   # solo con la limitación L1
```

## Destruir (al final de cada sesión)

```bash
cd infra
terraform destroy -var-file=env/produccion.tfvars
```

El grupo `rg-tfstate` (estado de Terraform) no se destruye: cuesta centavos al mes y sin él no se puede volver a destruir la plataforma.

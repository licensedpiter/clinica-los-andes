# Plataforma de citas · Clínica Los Andes (AAS8501 · Caso B)

Infraestructura en Azure creada con Terraform. Estado del proyecto: **bloque 1 (red + AKS + ACR)**.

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
.github/workflows/        Pipeline de Terraform (plan / apply / destroy)
```

## Limitaciones

El directorio de la UDI no permite crear identidades administradas. El código usa un service
principal en su lugar y deja la solución ideal detrás de interruptores. Detalle y evidencia en
[docs/limitaciones.md](docs/limitaciones.md).

## Opción A: desde GitHub Actions

`Actions → terraform → Run workflow`, elegir la acción (`plan`, `apply`, `destroy`) y el entorno.
GitHub entra a Azure con OIDC (credencial federada), sin contraseñas guardadas.
Secretos del repositorio: `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`.

## Opción B: desde una computadora (prueba de reproducibilidad)

Requisitos: Azure CLI, Terraform >= 1.6, kubectl (`az aks install-cli`), Git Bash o Linux/WSL.

```bash
az login
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
# Solo en el directorio de la UDI (limitación L1): datos del service principal del clúster
export TF_VAR_aks_sp_client_id=<appId> TF_VAR_aks_sp_object_id=<objectId> TF_VAR_aks_sp_secret=<secreto>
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
```

## Destruir (al final de cada sesión)

```bash
cd infra
terraform destroy -var-file=env/produccion.tfvars
```

El grupo `rg-tfstate` (estado de Terraform) no se destruye: cuesta centavos al mes y sin él no se puede volver a destruir la plataforma.

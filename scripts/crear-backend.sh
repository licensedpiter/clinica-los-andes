#!/usr/bin/env bash
# Crea (si no existe) la cuenta de almacenamiento donde Terraform guarda su estado.
# Es lo único que no se destruye entre sesiones: sin él no se podría hacer destroy.
# Uso: ./scripts/crear-backend.sh <region>      (requiere az login)
# Imprime SA=<nombre> para usarlo en terraform init.
set -euo pipefail
REGION="${1:?Uso: $0 <region>}"
SUB=$(az account show --query id -o tsv)
SA="tfclinica$(echo "$SUB" | tr -d '-' | cut -c1-12)"
TAGS=(centro_costo=clinica-los-andes entorno=compartido propietario=grupo-aas8501)

# En una suscripción nueva los proveedores no están registrados (error SubscriptionNotFound).
for ns in Microsoft.Storage Microsoft.ContainerService Microsoft.DBforPostgreSQL Microsoft.KeyVault \
          Microsoft.OperationalInsights Microsoft.OperationsManagement Microsoft.Insights Microsoft.ContainerRegistry Microsoft.Security; do
  [ "$(az provider show -n "$ns" --query registrationState -o tsv 2>/dev/null)" = "Registered" ] || \
    az provider register -n "$ns" --wait -o none >&2
done

az group show -n rg-tfstate -o none 2>/dev/null || az group create -n rg-tfstate -l "$REGION" --tags "${TAGS[@]}" -o none
if ! az storage account show -n "$SA" -g rg-tfstate -o none 2>/dev/null; then
  az storage account create -n "$SA" -g rg-tfstate -l "$REGION" \
    --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
    --allow-blob-public-access false --tags "${TAGS[@]}" -o none
fi
az storage container create -n tfstate --account-name "$SA" --auth-mode key -o none
echo "SA=$SA"

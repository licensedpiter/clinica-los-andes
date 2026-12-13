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

az group show -n rg-tfstate -o none 2>/dev/null || az group create -n rg-tfstate -l "$REGION" --tags "${TAGS[@]}" -o none
if ! az storage account show -n "$SA" -g rg-tfstate -o none 2>/dev/null; then
  az storage account create -n "$SA" -g rg-tfstate -l "$REGION" \
    --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 \
    --allow-blob-public-access false --tags "${TAGS[@]}" -o none
fi
az storage container create -n tfstate --account-name "$SA" --auth-mode key -o none
echo "SA=$SA"

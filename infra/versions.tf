terraform {
  required_version = ">= 1.6"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
  # Estado remoto en una cuenta de almacenamiento de Azure (fuera del repositorio).
  # Los datos de la cuenta se pasan en `terraform init -backend-config=...` (ver README).
  backend "azurerm" {}
}

# La suscripción se toma de la variable de entorno ARM_SUBSCRIPTION_ID
# (ver README), así no queda escrita en el código.
provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = false
    }
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
  }
}

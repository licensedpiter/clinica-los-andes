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
    azapi = {
      source  = "azure/azapi"
      version = "~> 2.0"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
    # Para instalar el CSI driver en el clúster (bloque 2). helm 2.x usa el bloque kubernetes {}.
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.17"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35"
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

# Kubernetes y Helm se conectan al clúster recién creado con su certificado de administrador.
# (El certificado queda en el estado de Terraform, que vive cifrado en Azure Storage, no en Git.)
locals {
  kube = azurerm_kubernetes_cluster.aks.kube_config[0]
}

provider "kubernetes" {
  host                   = local.kube.host
  client_certificate     = base64decode(local.kube.client_certificate)
  client_key             = base64decode(local.kube.client_key)
  cluster_ca_certificate = base64decode(local.kube.cluster_ca_certificate)
}

provider "helm" {
  kubernetes {
    host                   = local.kube.host
    client_certificate     = base64decode(local.kube.client_certificate)
    client_key             = base64decode(local.kube.client_key)
    cluster_ca_certificate = base64decode(local.kube.cluster_ca_certificate)
  }
}

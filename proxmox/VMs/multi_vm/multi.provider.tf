###===================================================================================###
#
#  File:  multi.provider.tf
#  Created By: Karl Vietmeier
#
#  Provider: bpg/proxmox (Proxmox VE API). Prefer API token via tfvars or
#  PROXMOX_VE_API_TOKEN. Username/password also works for lab use.
#
###===================================================================================###

terraform {
  required_version = ">= 1.6.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.127.0"
    }
    cloudinit = {
      source  = "hashicorp/cloudinit"
      version = "~> 2.3"
    }
  }
}

provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_tls_insecure
}

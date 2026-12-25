###===================================================================================###
#
#  File:  multi.variables.tf
#  Created By: Karl Vietmeier
#
#  Identical client pool — mirrors aws/ec2/multi_vm and gcp/VMs/multi_vm.
#  Day-0 tools come from scripts/cloud-init (strata + fio/elbencho/~/tools).
#
###===================================================================================###

variable "proxmox_endpoint" {
  description = "Proxmox API URL (e.g. https://192.168.1.10:8006/)"
  type        = string
}

variable "proxmox_api_token" {
  description = "API token: user@realm!tokenid=uuid (or set PROXMOX_VE_API_TOKEN and leave empty)"
  type        = string
  sensitive   = true
  default     = null
}

variable "proxmox_tls_insecure" {
  description = "Skip TLS verify (lab self-signed certs)"
  type        = bool
  default     = true
}

variable "node_name" {
  description = "Proxmox node to place the VMs on"
  type        = string
  default     = "pve"
}

variable "datastore_id" {
  description = "Datastore for VM disks (e.g. local-lvm)"
  type        = string
  default     = "local-lvm"
}

variable "snippet_datastore_id" {
  description = "Datastore that allows iso (and import) content — used for cloud image + seed ISO"
  type        = string
  default     = "local"
}

variable "bridge" {
  description = "Linux bridge for the NIC (e.g. vmbr0)"
  type        = string
  default     = "vmbr0"
}

variable "vlan_id" {
  description = "Optional VLAN tag; null = untagged"
  type        = number
  default     = null
}

variable "vm_count" {
  description = "Number of VMs when vm_names is empty"
  type        = number
  default     = 3
}

variable "vm_name_prefix" {
  description = "Prefix applied to every VM name (e.g. kv- → kv-copper)"
  type        = string
  default     = "kv-"
}

variable "vm_base_name" {
  description = "Base name for numbered mode: {prefix}{base}01, 02, …"
  type        = string
  default     = "linux"
}

variable "vm_names" {
  description = "Optional short names (e.g. copper, lead). Non-empty → fleet size = length"
  type        = list(string)
  default     = []
}

variable "vm_id_start" {
  description = "First Proxmox VMID; each VM gets start + index. null = auto-assign"
  type        = number
  default     = null
}

variable "ssh_user" {
  description = "Shared SSH / Ansible user (strata after universal cloud-init)"
  type        = string
  default     = "strata"
}

variable "ssh_key_file" {
  description = "Path to SSH public key file (multi-line OK)"
  type        = string
}

variable "console_password" {
  description = "Password for Proxmox console login (root + cloud image user). SSH stays key-only."
  type        = string
  sensitive   = true
}

variable "cpu_cores" {
  description = "vCPU cores per VM"
  type        = number
  default     = 2
}

variable "memory_mb" {
  description = "RAM in MiB per VM"
  type        = number
  default     = 4096
}

variable "disk_size_gb" {
  description = "Boot disk size in GiB (tools builds need headroom)"
  type        = number
  default     = 50
}

variable "cloud_image_url" {
  description = "Rocky 9 GenericCloud qcow2 URL"
  type        = string
  default     = "https://download.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2"
}

variable "cloud_image_file_name" {
  description = "Stored file name on the Proxmox datastore (.qcow2)"
  type        = string
  default     = "Rocky-9-GenericCloud-Base.latest.x86_64.qcow2"
}

variable "cloud_image_user" {
  description = "Default user baked into the cloud image (Rocky GenericCloud = rocky)"
  type        = string
  default     = "rocky"
}

variable "cloud_image_file_id" {
  description = "Existing Import volume ID (e.g. filer:import/Rocky-9-….qcow2). null = download via cloud_image_url"
  type        = string
  default     = null
}

variable "assign_static_ip" {
  description = "If true, assign static IPv4 from ip_cidr + ip_start_offset"
  type        = bool
  default     = false
}

variable "ip_cidr" {
  description = "Subnet CIDR for static IPs (e.g. 192.168.1.0/24)"
  type        = string
  default     = "192.168.1.0/24"
}

variable "ip_gateway" {
  description = "Default gateway when assign_static_ip is true"
  type        = string
  default     = "192.168.1.1"
}

variable "ip_start_offset" {
  description = "Host offset for static private IPs when assign_static_ip is true"
  type        = number
  default     = 20
}

variable "dns_servers" {
  description = "DNS servers written into NoCloud network-config"
  type        = list(string)
  default     = ["1.1.1.1", "8.8.8.8"]
}

variable "bootstrap_timeout" {
  description = "Seconds to wait for cloud-init (lab_bootstrap compiles can exceed 30m)"
  type        = number
  default     = 3600
}

variable "tags" {
  description = "Proxmox tags on each VM"
  type        = list(string)
  default     = ["terraform", "lab-client"]
}

locals {
  ci_path = "${path.module}/../../../scripts/cloud-init"

  ssh_keys = [
    for line in split("\n", trimspace(file(var.ssh_key_file))) : trimspace(line)
    if length(trimspace(line)) > 0 && !startswith(trimspace(line), "#")
  ]

  vm_name_list = length(var.vm_names) > 0 ? [
    for n in var.vm_names : "${var.vm_name_prefix}${n}"
    ] : [
    for i in range(var.vm_count) : format("%s%s%02d", var.vm_name_prefix, var.vm_base_name, i + 1)
  ]

  vms = {
    for idx, name in local.vm_name_list : name => {
      ssh_user = var.ssh_user
      index    = idx
      vm_id    = var.vm_id_start != null ? var.vm_id_start + idx : null
      ipv4 = var.assign_static_ip ? format(
        "%s/%s",
        cidrhost(var.ip_cidr, var.ip_start_offset + idx),
        split("/", var.ip_cidr)[1]
      ) : null
    }
  }
}

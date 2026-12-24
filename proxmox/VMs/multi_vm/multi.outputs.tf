###===================================================================================###
#
#  File:  multi.outputs.tf
#  Created By: Karl Vietmeier
#
###===================================================================================###

output "vm_names" {
  value       = keys(local.vms)
  description = "Names of the client VMs"
}

output "vm_users" {
  value       = { for name, spec in local.vms : name => spec.ssh_user }
  description = "Map of VM name → SSH username (shared strata)"
}

output "vm_ids" {
  value       = { for name, vm in proxmox_virtual_environment_vm.vm : name => vm.vm_id }
  description = "Map of VM name → Proxmox VMID"
}

output "vm_private_ips" {
  value = {
    for name, boot in proxmox_cloudinit_bootstrap.lab :
    name => try(values(boot.ipv4_addresses)[0][0], local.vms[name].ipv4 != null ? split("/", local.vms[name].ipv4)[0] : null)
  }
  description = "Map of VM name → primary IPv4 (guest agent; static fallback)"
}

output "ssh_commands" {
  value = {
    for name, boot in proxmox_cloudinit_bootstrap.lab :
    name => format(
      "ssh %s@%s",
      local.vms[name].ssh_user,
      try(values(boot.ipv4_addresses)[0][0], local.vms[name].ipv4 != null ? split("/", local.vms[name].ipv4)[0] : "<pending>")
    )
  }
  description = "SSH commands per VM (user strata)"
}

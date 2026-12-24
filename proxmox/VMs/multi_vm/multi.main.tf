###===================================================================================###
#
#  File:  multi.main.tf
#  Created By: Karl Vietmeier
#
#  Provisions N Proxmox VMs from a Rocky 9 cloud image with shared cloud-init
#  (scripts/cloud-init). Uses proxmox_cloudinit_bootstrap (NoCloud seed via API -
#  no node SSH / snippets datastore required). Set cloud_image_file_id to reuse
#  an Import already on the datastore (skips download).
#
###===================================================================================###

resource "proxmox_download_file" "rocky_cloud_image" {
  count = var.cloud_image_file_id == null ? 1 : 0

  content_type = "import"
  datastore_id = var.snippet_datastore_id
  node_name    = var.node_name
  url          = var.cloud_image_url
  file_name    = var.cloud_image_file_name
}

locals {
  cloud_image_id = coalesce(
    var.cloud_image_file_id,
    try(proxmox_download_file.rocky_cloud_image[0].id, null)
  )
}

# MIME multipart: (1) qemu-guest-agent + SSH keys, (2) universal lab tools bootstrap.
data "cloudinit_config" "lab" {
  for_each = local.vms

  gzip          = false
  base64_encode = false

  part {
    content_type = "text/cloud-config"
    filename     = "proxmox.yaml"
    content      = <<-EOT
    #cloud-config
    hostname: ${each.key}
    fqdn: ${each.key}.lab.example.com
    package_update: true
    packages:
      - qemu-guest-agent
    users:
      - default
      - name: ${var.cloud_image_user}
        groups: [wheel]
        shell: /bin/bash
        sudo: ALL=(ALL) NOPASSWD:ALL
        ssh_authorized_keys:
    ${indent(4, join("\n", [for k in local.ssh_keys : "- ${k}"]))}
      - name: ${var.ssh_user}
        gecos: Strata lab user
        groups: [wheel]
        shell: /bin/bash
        sudo: ALL=(ALL) NOPASSWD:ALL
        lock_passwd: true
        ssh_authorized_keys:
    ${indent(4, join("\n", [for k in local.ssh_keys : "- ${k}"]))}
    runcmd:
      # RHEL-family: allow guest-agent to read cloud-init result (proxmox_cloudinit_bootstrap)
      - sed -i -E '/^FILTER_RPC_ARGS=/ s/--allow-rpcs=/--allow-rpcs=guest-file-open,guest-file-read,guest-file-close,/' /etc/sysconfig/qemu-ga
      - sed -i -E '/^(BLACKLIST_RPC|BLOCK_RPCS)=/ { s/guest-file-(open|read|close),?//g; s/,("?)$$/\1/; }' /etc/sysconfig/qemu-ga
      - setsebool -P virt_qemu_ga_read_nonsecurity_files on
      - [systemctl, enable, --now, qemu-guest-agent]
      - [systemctl, restart, qemu-guest-agent]
    EOT
  }

  part {
    content_type = "text/cloud-config"
    filename     = "lab.yaml"
    # Same rendered file as aws/gcp/azure multi_vm (re-run scripts/cloud-init/render_cloud_init.sh after bootstrap edits)
    content = file("${local.ci_path}/cloud-init-universal.yaml")
  }
}

resource "proxmox_virtual_environment_vm" "vm" {
  for_each = local.vms

  name        = each.key
  node_name   = var.node_name
  vm_id       = each.value.vm_id
  description = "Managed by Terraform - lab client"
  tags        = var.tags
  machine     = "q35"

  # bootstrap resource starts the VM
  started         = false
  stop_on_destroy = true

  agent {
    enabled = true
  }

  cpu {
    cores = var.cpu_cores
    type  = "host"
  }

  memory {
    dedicated = var.memory_mb
  }

  disk {
    datastore_id = var.datastore_id
    import_from  = local.cloud_image_id
    interface    = "virtio0"
    iothread     = true
    discard      = "on"
    size         = var.disk_size_gb
  }

  # Empty CD-ROM slot for the temporary NoCloud seed ISO
  cdrom {
    interface = "ide0"
    file_id   = "none"
  }

  network_device {
    bridge  = var.bridge
    vlan_id = var.vlan_id
    model   = "virtio"
  }

  operating_system {
    type = "l26"
  }

  lifecycle {
    ignore_changes = [started]
  }
}

resource "proxmox_cloudinit_bootstrap" "lab" {
  for_each = local.vms

  vm_id        = proxmox_virtual_environment_vm.vm[each.key].vm_id
  datastore_id = var.snippet_datastore_id
  timeout      = var.bootstrap_timeout
  user_data    = data.cloudinit_config.lab[each.key].rendered

  network_config = yamlencode({
    version = 1
    config = concat(
      [
        {
          type        = "physical"
          name        = "eth0"
          mac_address = lower(proxmox_virtual_environment_vm.vm[each.key].network_device[0].mac_address)
          subnets = var.assign_static_ip ? [
            {
              type    = "static"
              address = each.value.ipv4
              gateway = var.ip_gateway
            }
            ] : [
            { type = "dhcp" }
          ]
        }
      ],
      [
        {
          type    = "nameserver"
          address = var.dns_servers
        }
      ]
    )
  })

  lifecycle {
    replace_triggered_by = [proxmox_virtual_environment_vm.vm[each.key].id]
  }
}

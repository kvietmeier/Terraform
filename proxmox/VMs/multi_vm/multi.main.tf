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
    # Rocky GenericCloud defaults disable_root: true (locks root). Override for
    # Proxmox console + lab SSH password login (same password for root/rocky/strata).
    disable_root: false
    ssh_pwauth: true
    chpasswd:
      expire: false
      users:
        - name: root
          password: ${jsonencode(var.console_password)}
          type: text
        - name: ${var.cloud_image_user}
          password: ${jsonencode(var.console_password)}
          type: text
        - name: ${var.ssh_user}
          password: ${jsonencode(var.console_password)}
          type: text
    users:
      - default
      - name: root
        lock_passwd: false
      - name: ${var.cloud_image_user}
        groups: [wheel]
        shell: /bin/bash
        sudo: ALL=(ALL) NOPASSWD:ALL
        lock_passwd: false
        ssh_authorized_keys:
${join("\n", [for k in local.ssh_keys : "          - ${k}"])}
      - name: ${var.ssh_user}
        gecos: Strata lab user
        groups: [wheel]
        shell: /bin/bash
        sudo: ALL=(ALL) NOPASSWD:ALL
        lock_passwd: false
        ssh_authorized_keys:
${join("\n", [for k in local.ssh_keys : "          - ${k}"])}
    write_files:
      # b64 avoids YAML | indent eating the key material (was leaving empty authorized_keys)
      - path: /etc/ssh/lab_authorized_keys
        permissions: "0644"
        encoding: b64
        content: ${base64encode(join("\n", concat(local.ssh_keys, [""])))}
      - path: /usr/local/sbin/unlock-qemu-ga.sh
        permissions: "0755"
        content: |
          #!/bin/bash
          # Rocky/RHEL 9: allow guest-file-* so Proxmox/agent can read guest files
          conf=/etc/sysconfig/qemu-ga
          [[ -f $$conf ]] || exit 0
          sed -i -E '/^FILTER_RPC_ARGS=/ s/--allow-rpcs=/--allow-rpcs=guest-file-open,guest-file-close,guest-file-read,guest-file-write,/' "$$conf" || true
          if ! grep -q 'guest-file-open' "$$conf"; then
            sed -i 's/guest-get-cpustats"/guest-get-cpustats,guest-file-open,guest-file-close,guest-file-read,guest-file-write"/' "$$conf" || true
          fi
          sed -i -E '/^(BLACKLIST_RPC|BLOCK_RPCS)=/ { s/guest-file-(open|read|close|write),?//g; s/,("?)$$/\1/; }' "$$conf" || true
          command -v setsebool >/dev/null && setsebool -P virt_qemu_ga_read_nonsecurity_files on || true
          systemctl enable qemu-guest-agent || true
          systemctl restart qemu-guest-agent || true
      - path: /usr/local/sbin/install-lab-ssh-keys.sh
        permissions: "0755"
        content: |
          #!/bin/bash
          keys=/etc/ssh/lab_authorized_keys
          [[ -s $$keys ]] || exit 0
          for home_user in root ${var.cloud_image_user} ${var.ssh_user}; do
            if [[ $$home_user == root ]]; then
              home=/root
            else
              id "$$home_user" >/dev/null 2>&1 || continue
              home=/home/$$home_user
            fi
            mkdir -p "$$home/.ssh"
            touch "$$home/.ssh/authorized_keys"
            while IFS= read -r line; do
              [[ -z $$line || $$line == \#* ]] && continue
              grep -qxF "$$line" "$$home/.ssh/authorized_keys" || echo "$$line" >> "$$home/.ssh/authorized_keys"
            done < "$$keys"
            chmod 700 "$$home/.ssh"
            chmod 600 "$$home/.ssh/authorized_keys"
            if [[ $$home_user == root ]]; then
              chown -R root:root "$$home/.ssh"
            else
              chown -R "$$home_user:$$home_user" "$$home/.ssh"
            fi
          done
    runcmd:
      - [/usr/local/sbin/unlock-qemu-ga.sh]
      - [/usr/local/sbin/install-lab-ssh-keys.sh]
    # Bootstrap waits for poweroff (avoids guest-file-open during cloud-init)
    power_state:
      mode: poweroff
      timeout: 36000
      condition: true
    EOT
  }

  part {
    content_type = "text/cloud-config"
    filename     = "lab.yaml"
    # Same rendered file as aws/gcp/azure multi_vm (re-run scripts/cloud-init/render_cloud_init.sh after bootstrap edits)
    content = file("${local.ci_path}/cloud-init-universal.yaml")
  }

  # After lab users/bootstrap: re-apply keys (universal users: strata has no ssh_authorized_keys)
  part {
    content_type = "text/cloud-config"
    filename     = "keys-final.yaml"
    content      = <<-EOT
    #cloud-config
    runcmd:
      - [/usr/local/sbin/install-lab-ssh-keys.sh]
    EOT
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
  # Rocky blocks guest-file-*; wait for guest poweroff instead of reading result.json
  wait_for  = "poweroff"
  user_data = data.cloudinit_config.lab[each.key].rendered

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

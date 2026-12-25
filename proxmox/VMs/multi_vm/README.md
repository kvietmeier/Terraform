# multi_vm: Identical Linux client pool (Proxmox)

Creates N Proxmox VMs from a **Rocky Linux 9** GenericCloud image with the shared
lab cloud-init ([`scripts/cloud-init`](../../../scripts/cloud-init/)): user
**`strata`**, devops packages, fio/elbencho binaries, `~/tools` clones.

Naming and day-2 handoff match [`aws/ec2/multi_vm`](../../../aws/ec2/multi_vm/),
[`gcp/VMs/multi_vm`](../../../gcp/VMs/multi_vm/), and
[`azure/VMs/multi_vm`](../../../azure/VMs/multi_vm/).

Provider: [`bpg/proxmox`](https://registry.terraform.io/providers/bpg/proxmox/latest).

---

## Requirements

| Need | Notes |
|------|--------|
| Proxmox VE 8.x / 9.x | 9.x preferred by the provider |
| Terraform ≥ 1.6 | |
| API token | `Datastore.Allocate`, `VM.Allocate`, `VM.Config.*`, `VM.Monitor`, `VM.PowerMgmt` on the target path; ISO upload on the seed datastore |
| Seed / Import datastore | **Import** + **ISO** content types (UI: Storage → Import / ISO Images) |
| Disk datastore | shared or local (e.g. `local-lvm`, NFS filer) |
| Optional existing image | Set `cloud_image_file_id` (e.g. `filer:import/Rocky-9-….qcow2`) to skip download |
| Bridge | e.g. `vmbr0` with DHCP or plan static IPs |
| SSH public key file | Injected for image user (`rocky`) + `strata` |
| `console_password` | Proxmox console login for `root` + image user; SSH stays key-only |

No SSH to the Proxmox **node** and no snippets datastore: cloud-init is applied once via
`proxmox_cloudinit_bootstrap` (temporary NoCloud seed ISO over the API).

First `apply` downloads the Rocky 9 cloud image and blocks until cloud-init finishes
(lab tool compiles can take a long time - default wait is 3600s). Image default user
is `rocky`; Ansible/day-2 still use `strata`.

## Naming

| Mode | Vars | Example names |
|------|------|---------------|
| Named list (demo default) | `vm_name_prefix` + `vm_names` | `kv-copper` … |
| Numbered | `vm_name_prefix` + `vm_base_name` + `vm_count` | `kv-linux01`, … |

## Deploy

```bash
cd proxmox/VMs/multi_vm
cp multi.auto.tfvars.example multi.auto.tfvars
# edit endpoint, token, node, bridge, ssh_key_file, vm_names
terraform init && terraform apply
```

Optional: set `PROXMOX_VE_API_TOKEN` instead of putting the token in tfvars.

## Outputs (Ansible handoff)

- `vm_names`, `vm_ids`, `vm_private_ips`, `vm_users`
- `ssh_commands` (`ssh strata@…`)

## Day-2

```bash
# After inventory.ini from vm_private_ips
ansible-playbook -i inventory.ini site.yml --tags client,install_driver
```

Day-2 roles: [kvietmeier/ansible](https://github.com/kvietmeier/ansible).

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
| `console_password` | Password for `root`, image user (`rocky`), and `strata` (console + SSH) |

No SSH to the Proxmox **node** and no snippets datastore: cloud-init is applied once via
`proxmox_cloudinit_bootstrap` (temporary NoCloud seed ISO over the API).

Bootstrap uses `wait_for = "poweroff"`: cloud-init runs lab tools, then powers the
guest off; Terraform removes the seed ISO and starts the VM. Lab tool compiles often
take **10–90+ minutes** - set `bootstrap_timeout` high enough (e.g. `7200`). Image
default user is `rocky`; Ansible/day-2 still use `strata`.

Point `ssh_key_file` at your lab public key (e.g. copy from `~/.ssh/admin_keys/lab_key_ed25519.pub`
into `secrets/ssh_keys.txt`).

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

## Troubleshooting / hygiene

### Leftover seed ISO (`cloudinit-bootstrap-<vmid>.iso already exists`)

Interrupted or timed-out bootstrap leaves the NoCloud seed on the ISO datastore.
Delete it before the next apply (replace `<vmid>` / storage / node as needed):

```bash
# UI: Storage → ISO Images → delete cloudinit-bootstrap-<vmid>.iso
# Eject from the VM CDROM first if the VM still exists.

ENDPOINT=$(grep proxmox_endpoint multi.auto.tfvars | sed 's/.*= *"\(.*\)"/\1/' | sed 's:/*$::')
TOKEN=$(grep proxmox_api_token multi.auto.tfvars | sed 's/.*= *"\(.*\)"/\1/')
curl -sk -X DELETE -H "Authorization: PVEAPIToken=${TOKEN}" \
  "${ENDPOINT}/api2/json/nodes/var-sol-prox01/storage/filer-data-var3-sol-prox/content/filer-data-var3-sol-prox%3Aiso%2Fcloudinit-bootstrap-<vmid>.iso"
```

Then `terraform apply` again.

### VM deleted in UI but still in Terraform state

```bash
terraform state list
terraform state rm 'proxmox_virtual_environment_vm.vm["kv-copper"]'
# also remove bootstrap if present:
# terraform state rm 'proxmox_cloudinit_bootstrap.lab["kv-copper"]'
# delete leftover seed ISO (above), then:
terraform apply
```

### State lock (`Error acquiring the state lock`)

Another `terraform apply`/`destroy` on this machine still holds `terraform.tfstate`
(often a long bootstrap). Find it (`ps aux | grep terraform`), wait for it to finish,
or stop that process, then retry. Do not run two applies in the same directory at once.

### Watch cloud-init from the Proxmox console

Set `console_password` in `multi.auto.tfvars`. Same password for `root`, `rocky`, and
`strata` on console and SSH (`ssh_pwauth: true`). Config sets `disable_root: false`
because Rocky GenericCloud otherwise locks root even after `chpasswd`.

```bash
cloud-init status --long
tail -f /var/log/cloud-init-output.log
```

Password / SSH keys only apply on **first boot**. After changing them, destroy and
recreate the VM (or `-replace` the VM resource) - do not expect an in-place update.
If console login fails on an already-booting VM, that apply predates the fix - finish
or destroy, delete any leftover seed ISO, then apply again.

### API token 403 on create

User/group ACLs do not always cover an API token with privilege separation. Add an
ACL for the **token** on `/`, or recreate the token with privilege separation off.

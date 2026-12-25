# multi_vm: Identical Linux client pool (GCP)

- Creates N private-only GCP VMs with shared cloud-init, a single SSH user (**`strata`**), subnet, and SA. No public IP.
- Naming and functionality is mirrored in; [`aws/ec2/multi_vm`](../../../aws/ec2/multi_vm/) and [`azure/VMs/multi_vm`](../../../azure/VMs/multi_vm/).
- Unique per-VM specs using a map() vs. list (): [`../multi_vm_map/`](../multi_vm_map/).

---

## Naming

| Mode | Vars | Example names |
|------|------|---------------|
| Named list (demo default) | `vm_name_prefix` + `vm_names` | `kv-copper` … `kv-gneiss` |
| Numbered | `vm_name_prefix` + `vm_base_name` + `vm_count` | `kv-linux01`, … |

- Creates one SSH user on every host (`ssh_user = "strata"`).

## Deploy

```bash
cd gcp/VMs/multi_vm
cp multi.auto.tfvars.example multi.auto.tfvars
# edit project_id, subnet, sa, keys, vm_names
terraform init && terraform apply
```

Cloud-init: [`scripts/cloud-init/cloud-init-universal.yaml`](../../../scripts/cloud-init/cloud-init-universal.yaml).

Optional static private IPs: `assign_static_ip = true` + `ip_start_offset`.

## Outputs (Ansible handoff)

- `vm_names`, `vm_private_ips`, `vm_users`
- IAP `ssh_commands`
- gcloud `start|stop\serial port` commands

## Day-2

NFS driver, extra users, elbencho scripts, etc.

```bash
# After updating inventory.ini from vm_private_ips
ansible-playbook -i inventory.ini site.yml --tags client,install_driver
```

Day-2 roles: [kvietmeier/ansible](https://github.com/kvietmeier/ansible)
(`vast_client` + `vast_nfs`). Access: `gcloud compute ssh strata@kv-copper --tunnel-through-iap …`.

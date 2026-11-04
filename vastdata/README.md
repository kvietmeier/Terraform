# vastdata/ — VAST Data provider examples

Working examples for the [VAST Data Terraform provider](https://registry.terraform.io/providers/vast-data/vastdata/latest/docs).

Provider authentication is via environment variables; `TF_VAR_*`.

## Start here

1. [`simple_query/`](simple_query/) — auth/connectivity quick test  
2. [`basic_cluster/`](basic_cluster/) — Baseline (tenants, users, NFS/S3 views)  
3. [`createviews/`](createviews/) or [`lab_share/`](lab_share/) — against an existing VIP pool  

```bash
export TF_VAR_vast_host="192.168.1.100"
export TF_VAR_vast_username="admin"
export TF_VAR_vast_password="YourActualVMSPasswordHere"

cd simple_query
cp sq.auto.tfvars.example sq.auto.tfvars   # Eit as needed
terraform init && terraform apply
```

## Folder Layout

| Directory | Purpose |
|-----------|---------|
| [`provider/`](provider/) | Portable env-driven provider pattern |
| [`simple_query/`](simple_query/) | Login smoke test |
| [`basic_cluster/`](basic_cluster/) | Demo/POC baseline cluster config |
| [`complete_cluster_config/`](complete_cluster_config/) | Full end-to-end config (VIP, DNS, AD, …) |
| [`cluster_gcp/`](cluster_gcp/) | Full-config sibling with GCP-oriented naming |
| [`createviews/`](createviews/) | NFS views/policies on an existing VIP pool |
| [`lab_share/`](lab_share/) | Wide-open NFS+S3 lab dump share (**lab only, not prod**) |
| [`view_policy_schema/`](view_policy_schema/) | Fully documented view-policy schema reference + compact examples |
| [`block_volumes/`](block_volumes/) | Block subsystem/volume/host-mapping |
| [`protected_path/`](protected_path/) | Protected-path pattern |
| [`policies/`](policies/) | S3 policy JSON examples ([README](policies/README.md)) |

---  

# k8s-test

Single-node Talos Linux cluster on `yesod` for trying Talos, Kubernetes, or machine config changes before applying them to [k8s](../k8s/README.md).

Uses the same tasks, module (`talos_cluster`), machine config patches, and bootstrap flow as [k8s](../k8s/README.md), under the `k8s-test:` namespace (or without the prefix from this directory). Destroy it with `task k8s-test:destroy` when done testing.

## Differences from `k8s`

| VM | VMID | Proxmox node | Role | IP | vCPU | RAM | Disk | Network |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `k8s-test-yesod` | 919 | `yesod` | `controlplane` | `192.168.110.199` | 2 | 4096 MB | 32 GB | `vmbr0` (VLAN 100) |

- Symlinks `backend.tf`, `main.tf`, and `variable.tf` to `../k8s/` (and `providers.tf` to `../../shared/providers.tf`).
- Versions and schematic live in `k8s-test.auto.tfvars` (keep in sync with `k8s.auto.tfvars` and `task pve:talos-template`).
- `task k8s-test:config` writes `ansible/artifacts/k8s-test.{kubeconfig,talosconfig,hod.kubeconfig}`.
- `task k8s-test:tunnel` already defaults `TALOS_ENDPOINT` to `192.168.110.199`, so off-LAN access uses `k8s-test.hod.kubeconfig` and `talosctl -e 127.0.0.1 -n 192.168.110.199 ...` without extra flags.
- `192.168.110.199` is not in `pve_firewall_ceph_clients` (`ansible/roles/pve_firewall/defaults/main.yml`), so Ceph RBD access from `k8s-test` is blocked unless temporarily added.

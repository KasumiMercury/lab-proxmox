# k8s

Talos Linux Kubernetes cluster. Terraform creates the VMs and configures Talos; there is no Ansible and no SSH on the nodes (use `talosctl`).

For trying Talos, Kubernetes, or patch changes before applying them here, use [k8s-test](../k8s-test/README.md).

## Commands

Run from the repository root (or without the `k8s:` prefix from this directory). Common Terraform tasks (`plan`, `apply`, `output`) follow [workflow and task naming](../../../README.md#workflow-and-task-naming):

```bash
task k8s:bootstrap                       # SEALED_SECRETS_KEY=<file> restores the sealed-secrets key first
task k8s:config                          # writes ansible/artifacts/k8s.{kubeconfig,talosconfig,hod.kubeconfig}
task k8s:hod-config                      # derives k8s.hod.kubeconfig from an existing k8s.kubeconfig
task k8s:tunnel                          # off-LAN SOCKS proxy + Talos API forward through root@hod
task k8s:argocd-password                 # initial admin password (until lab-argo disables admin)
task k8s:argocd-ui                       # port-forward Argo CD UI to http://localhost:8080 (PORT= overrides)
```

**Destroying the cluster**: `task k8s:destroy` tears down all three cluster VMs and their local disks (including etcd). Only run it when you intend to rebuild the cluster from scratch.

## Nodes

Defined in `k8s.auto.tfvars`:

| VM | VMID | Proxmox node | Role | IP | vCPU | RAM | Disk | Network |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `k8s-hod` | 810 | `hod` | `controlplane` | `192.168.110.181` | 3 | 10240 MB | 64 GB | `vmbr100` |
| `k8s-netzach` | 820 | `netzach` | `worker` | `192.168.110.182` | 3 | 10240 MB | 32 GB | `vmbr0` (VLAN 100) |
| `k8s-yesod` | 830 | `yesod` | `worker` | `192.168.110.183` | 4 | 6144 MB | 32 GB | `vmbr0` (VLAN 100) |

Exactly one node has `role = "controlplane"`; the Kubernetes API endpoint is its address (`https://192.168.110.181:6443`). `k8s-hod` also runs workloads (the control-plane taint is removed).

## Setup

### Prerequisites

- [lab-argo](https://github.com/KasumiMercury/lab-argo): Argo CD reads it from GitHub, not from a local checkout. Clone it next to this repository (`../lab-argo`) with `--recurse-submodules`.
- The NAS export `192.168.110.5:/nfs/k8s` allows the k8s VM subnet `192.168.110.0/24` with `no_root_squash` (backs the `nfs-csi` StorageClass in `lab-argo`).
- Tools from `mise.toml` (`talosctl`, `helm`, `yq`, `kubectl`) and the environment variables in [the root README](../../../README.md#prerequisites-and-environment-variables).
- Proxmox datacenter firewall admits these nodes to Ceph (`pve_firewall_ceph_clients`; see [the pve README](../../../ansible/environments/pve/README.md#firewall)).

### Steps

Run from the repository root unless noted:

1. Initialize the `cilium/` submodule (from [lab-cilium](https://github.com/KasumiMercury/lab-cilium), shared with `lab-argo`; see `cilium/README.md` for the contract):
   ```bash
   git submodule update --init
   ```
2. Create the Talos VM template once (see [Talos VM template](../../../ansible/environments/pve/README.md#talos-vm-template)):
   ```bash
   task pve:talos-template
   ```
3. Plan and create the cluster:
   ```bash
   task k8s:plan
   task k8s:apply
   ```
   This clones the VMs from `talos-template`, applies the machine configs over the Talos API (clones boot into maintenance mode with the static IP from the cloud-init drive), installs Talos to disk, and bootstraps etcd. Nodes stay `NotReady` until Cilium runs.
4. Bootstrap networking and Argo CD:
   ```bash
   task k8s:bootstrap
   # Or, to restore an exported sealed-secrets key before Argo CD starts so committed SealedSecrets decrypt without resealing:
   SEALED_SECRETS_KEY=<file> task k8s:bootstrap
   ```
   `k8s:bootstrap` runs `k8s:config` and then `kubernetes/bootstrap.sh`, which installs:
   - Gateway API CRDs (when `gatewayAPI.enabled` is true in `cilium/values.yaml`)
   - Cilium (chart pin and values from `cilium/version.yaml` and `cilium/values.yaml`)
   - CoreDNS topology spread (`kubernetes/coredns-spread.yaml`; Talos only prefers separate nodes, so both replicas would land on the first Ready node)
   - The optional sealed-secrets key (if passed)
   - Argo CD (`kubernetes/argocd.yaml`, chart pin and minimal bootstrap values)

   Each step is skipped when its result already exists, so the task can be rerun safely.
5. Check the cluster:
   ```bash
   export KUBECONFIG=$PWD/ansible/artifacts/k8s.kubeconfig TALOSCONFIG=$PWD/ansible/artifacts/k8s.talosconfig
   kubectl get nodes -o wide                                  # all three Ready
   talosctl -n 192.168.110.181 health
   kubectl -n kube-system exec ds/cilium -- cilium-dbg status | grep KubeProxyReplacement   # True
   ```
6. Hand over to `lab-argo`: in `../lab-argo`, run `task bootstrap` (applies the root app-of-apps `bootstrap/root.yaml`; `lab-argo`'s Taskfile uses the same kubeconfig by default).
   - `task k8s:argocd-password` prints the initial admin password (until `lab-argo` disables admin and deletes the secret).
   - `task k8s:argocd-ui` exposes the UI at `http://localhost:8080`. On the tailnet it is at `https://argocd.<tailnet>.ts.net`.
7. Without a restored sealed-secrets key, seal the credentials again in `lab-argo` once `sealed-secrets` is Healthy (`task seal:*`, see its README).

## How it works

### Module, versions, and upgrades

This directory is a standalone Terraform root module calling `terraform/modules/talos_cluster`. It has no `*_credential.sops.json` file and runs plain `terraform`.

- `talos_version`, `kubernetes_version`, and `schematic_id` are pinned in `k8s.auto.tfvars` (keep in sync with `k8s-test.auto.tfvars` and `task pve:talos-template` in `ansible/environments/pve/Taskfile.yml`; Renovate groups them with `talosctl` and `kubectl` in `mise.toml`).
- `schematic_id` is the Image Factory schematic with the `siderolabs/qemu-guest-agent` extension; both the template and the installer image come from it.
- Terraform does not upgrade running nodes. Upgrade running nodes with:
  ```bash
  talosctl upgrade --image factory.talos.dev/nocloud-installer/<schematic>:<version>
  ```
  and `talosctl upgrade-k8s` for Kubernetes. To refresh `talos-template` for future clones, see [Talos VM template](../../../ansible/environments/pve/README.md#talos-vm-template).

### Machine config patches

Located in `terraform/modules/talos_cluster/patches/`:

#### `common.yaml.tftpl` (every node)

- **Installer & disk**: sets the Image Factory installer image and `/dev/sda` disk selector, plus the static node hostname.
- **Pod and Service CIDRs**: `10.1.0.0/16` (pods, repeated in `lab-cilium` `values.yaml`) and `10.152.183.0/24` (Services); Talos' default Service CIDR (`10.96.0.0/12`) overlaps the Gateway LB pool (`10.100.0.0/28`) in `lab-argo`.
- **Resolver**: sets `forwardKubeDNSToHost: false` because CoreDNS forwarding to the host DNS breaks Cilium's eBPF host routing.
- **Logging**: ships service logs (`127.0.0.1:6050`) and kernel logs (`127.0.0.1:6051`) to the local Alloy DaemonSet.
- **Kubelet image GC**: sets high/low thresholds (`70%` / `60%`).

#### `firewall.yaml.tftpl` (every node)

- **Default policy**: Talos host firewall defaults to `ingress: block` (without it, unauthenticated etcd metrics `:2381` and other node ports would be exposed to the LAN).
- **Cluster ports**: allows intra-cluster TCP ports (etcd, Cilium health/Hubble, ceph-csi, node-exporter, Cilium/Envoy metrics, kubelet, controller-manager, scheduler, Alloy, trustd) and Cilium VXLAN UDP `8472` from cluster nodes and pods only.
- **API ports**: admits Kubernetes API (`6443`) and Talos API (`50000`) from the cluster and `admin_cidrs` (defined in `variable.tf`: admin LAN `192.168.0.0/24`, tailnet `100.64.0.0/10`, and `hod` `192.168.20.10/32`).

#### `controlplane.yaml` (control plane only)

- **CNI and kube-proxy**: removes Flannel and disables kube-proxy (Cilium replaces both).
- **Scheduling**: removes the control-plane taint so `k8s-hod` also runs workloads.
- **Metrics**: exposes etcd (`:2381`), controller-manager, and scheduler metrics on `0.0.0.0` for scraping.
- **Resource requests**: sets scheduler and API server CPU/memory requests.
- **Pod Security**: sets cluster defaults to `privileged` (as on MicroK8s) because CSI node plugins, Alloy, node-exporter, and Tailscale proxies need host access; application namespaces get stricter levels from Argo CD in `lab-argo`.

### VM settings and storage

Configured in `terraform/modules/talos_cluster/main.tf` and `variables.tf`:

- Full clones (`full_clone = true`) with `scsihw = "virtio-scsi-pci"` (not `virtio-scsi-single`, which hangs Talos bootstrap), disk `discard = true`, and QEMU guest agent enabled (`agent = 1`).
- Memory ballooning: `balloon = memory` keeps the balloon deflated so Talos (no memory hotplug) sees all allocated memory, while the balloon device still reports free pages back to the host.
- CPU type: cloned VMs default `cpu_type` to `host` (`talos-template` is created with `x86-64-v3`; some images such as `ceph-csi` 3.18 require at least `x86-64-v3`).
- Ceph RBD volumes use the kernel client (`krbd`): Talos 1.14.1+ carries the backport for the `aes256k` cephx keys that Ceph 19.2.6+ issues.

## Off the LAN (through hod)

The Talos host firewall admits the Talos API (`50000`) and Kubernetes API (`6443`) from `admin_cidrs`, which includes `hod` (`192.168.20.10`). Away from the LAN, `kubectl` reaches the API through an SSH SOCKS proxy on `hod` over the tailnet, and `talosctl` through a local TCP forward:

```bash
task k8s:tunnel                     # ssh -N -D 127.0.0.1:1080 -L 127.0.0.1:50000:192.168.110.181:50000 root@hod; keep it running
export KUBECONFIG=$PWD/ansible/artifacts/k8s.hod.kubeconfig TALOSCONFIG=$PWD/ansible/artifacts/k8s.talosconfig
kubectl get nodes
talosctl -e 127.0.0.1 -n 192.168.110.181 health
```

- `k8s.hod.kubeconfig` is `k8s.kubeconfig` with `proxy-url: socks5://127.0.0.1:1080`. `task k8s:config` writes both; `task k8s:hod-config` alone derives it from an existing kubeconfig.
- `PORT=` changes the SOCKS port for `k8s:tunnel` and `k8s:hod-config` (`JUMP_HOST=` and `TALOS_ENDPOINT=` can also be overridden on `k8s:tunnel`).
- `talosctl` ignores the SOCKS proxy, hence the local port forward; workers (e.g. `-n 192.168.110.182`) are reached through the control plane's `apid`.

## Logs and debugging

- Node logs: `talosctl -n <ip> logs kubelet` (also `etcd`, `containerd`, `dmesg`), or in Grafana as `{namespace="talos"}`.
- Shell on a node (Talos has no shell of its own; host filesystem is under `/host`):
  ```bash
  kubectl debug node/<name> -it --profile=sysadmin --image=nicolaka/netshoot
  ```

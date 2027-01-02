# arcane

[Arcane](https://getarcane.app/docs/get-started/lxc-container) Docker management stack (one manager and two agents) running with Docker Compose in `/opt/arcane` on three unprivileged Debian 13 LXCs.

## Commands

Run from the repository root (or without the `arcane:` prefix from this directory). Common Terraform and Ansible tasks (`plan`, `apply`, `ans:inventory`, `ans:ping`, `ans:hostvars-secrets`, `output`, `passwords`) follow [workflow and task naming](../../../README.md#workflow-and-task-naming):

```bash
task arcane:deploy                       # arcane:apply, then arcane:ans:run
task arcane:ans:run                      # runs ansible/playbooks/setup-arcane.yml
task arcane:ans:run -- --limit arcane_agent --tags arcane -e arcane_agent_token=<token>   # enroll agents
task arcane:ans:run -- --ssh-common-args='-o ProxyJump=root@hod'                          # off the LAN
```

**Destroying these containers**: `task arcane:destroy` fails while `prevent_destroy` is set (and the Proxmox `protection` flag blocks removal on the nodes). Destroying a container deletes its local Docker volumes; see [destroying a container](../../../README.md#destroying-a-container) for the removal procedure.

## Setup

1. Download the LXC templates once (see [LXC templates](../../../ansible/environments/pve/README.md#lxc-templates)):
   ```bash
   task pve:lxc-templates
   ```
2. Create the three containers and run the initial Ansible setup (starts the manager on `kether`; agents stay stopped until enrolled):
   ```bash
   task arcane:deploy
   ```
3. Apply the PVE guest firewall for CT 116 so LAN ports `3552` and `4318` are restricted to `binah` and `chesed` (see [the pve README](../../../ansible/environments/pve/README.md#firewall)):
   ```bash
   task pve:firewall
   ```
4. Log in to Tailscale on `kether`:
   ```bash
   tailscale up --advertise-tags=tag:container
   ```
   Then rerun `task arcane:ans:run` so `tailscale serve`, `ARCANE_APP_URL`, and the OpenTelemetry Collector are configured.
5. First login to the manager UI (`https://kether.<tailnet>.ts.net`): username `arcane`, initial password in `/var/lib/docker/volumes/arcane_arcane-data/_data/initial-admin-password` on `kether`. Set a new password before anything else (the API returns `403` until then).
6. Enroll the agents: create a token in `Agents -> Enrollment Tokens` (`Max Uses: 2` covers both agents), then run:
   ```bash
   task arcane:ans:run -- --limit arcane_agent --tags arcane -e arcane_agent_token=<token>
   ```
   The token is written to `/opt/arcane/.env` on the agents; once enrolled, each agent keeps its identity in its data volume.

## Containers

Defined in `arcane.auto.tfvars` (each container: 2 vCPUs, 1024 MB RAM, 512 MB swap, 16 GB rootfs on `local-lvm`):

| Container | VMID | Proxmox node | IP | Role | Network |
| --- | --- | --- | --- | --- | --- |
| `kether` | 116 | `hod` | `192.168.110.37` | `manager` | `vmbr100` (untagged) |
| `binah` | 117 | `yesod` | `192.168.110.38` | `agent` | `vmbr0` (VLAN 100) |
| `chesed` | 118 | `netzach` | `192.168.110.39` | `agent` | `vmbr0` (VLAN 100) |

`hod` reaches `192.168.110.0/24` through `vmbr100` (untagged); `yesod` and `netzach` reach it through `vmbr0` with VLAN tag 100.

## How it works

Configured by `ansible/playbooks/setup-arcane.yml` and `ansible/roles/arcane/`:

- **Manager and agents**: there is one manager (`kether`), while only the agents (`binah`, `chesed`) are spread across the other nodes. An agent opens no port; it connects to the manager (`ARCANE_MANAGER_API_URL`), and the manager manages each agent's Docker as its own environment.
- **`/proc` bind mounts**: a Docker container inside an LXC mounts its own procfs and sees the host node's memory and CPUs instead of the LXC's. The manager therefore bind-mounts the LXC's lxcfs files (`/proc/cpuinfo`, `loadavg`, `meminfo`, `stat`, `swaps`, `uptime`, plus `/sys/fs/cgroup:ro`), and the agents mount the LXC's whole `/proc` (with `pid: host`), as in the Arcane LXC guide.
- **Key and versions**: the manager's encryption key is generated once into `/opt/arcane/.env`. `arcane_version` (pins both manager and agent images), `arcane_otelcol_version`, and `arcane_tailscale_version` live in `ansible/roles/arcane/defaults/main.yml`.

### Access and firewall

- The manager UI is published to the tailnet (not the LAN) by `tailscale serve` as `https://kether.<tailnet>.ts.net`, which is also set as `ARCANE_APP_URL`.
- Port `3552` stays published on the LAN for the agents only.
- CT 116's PVE guest firewall (`pve_firewall_guests` in `ansible/roles/pve_firewall/defaults/main.yml`, applied by `task pve:firewall`) drops all other inbound traffic and admits only:
  - TCP `3552` (manager API) and TCP `4318` (OTLP/HTTP) from `binah` (`192.168.110.38`) and `chesed` (`192.168.110.39`)
  - SSH and Ping from the `management` ipset
  - UDP `41641` for Tailscale direct connections

### Telemetry

- **Path**: the manager and agents export metrics, traces, and logs over OTLP/HTTP (`OTEL_*`, `host.name` = container name) to an OpenTelemetry Collector on `kether` (`otel/opentelemetry-collector`, host network, port `4318`, admitted from `binah` and `chesed` by CT 116's guest firewall). The Collector forwards them to the k8s cluster's Alloy at `https://otel.<tailnet>.ts.net` (`lab-argo`).
- **Outbound proxy**: `kether`'s `tailscaled` runs in userspace-networking mode, which gives other processes no route to the tailnet. The Collector therefore sends through `tailscaled`'s outbound HTTP proxy (`--outbound-http-proxy-listen=127.0.0.1:1055`). The Collector is only added to `compose.yaml` once `kether` is logged in to Tailscale.
- **Destinations and self-metrics**: data lands in VictoriaMetrics (`arcane_*`), Loki (`service_name="arcane"`), and Tempo (`resource.service.name=arcane`). The Collector's own counters are on `127.0.0.1:8888/metrics` on `kether`.

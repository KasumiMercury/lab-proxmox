# monitoring

Metrics, logs, dashboards, and alerts for the Proxmox cluster and Ceph: VictoriaMetrics, VictoriaLogs, and Grafana on `strix`, fed by `vmagent` and `systemd-journal-upload` pushing from the Proxmox nodes.

## Commands

Run from the repository root (or without the `monitoring:` prefix from this directory; alias `mon`):

```bash
task monitoring:setup                    # alias: task mon:setup
task monitoring:setup -- --limit pve --tags vmagent
```

Runs `ansible/playbooks/setup-monitoring.yml` against the static inventory `ansible/inventory/hosts.yml` (Proxmox nodes as `root`, `strix` as `mercury` over Tailscale). Prompts for `strix`'s sudo password (`--ask-become-pass`).

## Required secrets

Stored in `ansible/inventory/host_vars/strix/secrets.sops.yaml` (see [the root README](../../../README.md#secrets)):

- `vault_tailscale_oauth_client_secret`: Tailscale OAuth client (scope `auth_keys`, tag `tag:strix`) shared with [zabbix](../zabbix/README.md). The tailnet policy needs `tag:strix` in `tagOwners`. Node state is kept in `/srv/monitoring/tailscale/state`, so the secret is only used on first login.
- `vault_grafana_github_client_id` / `vault_grafana_github_client_secret`: GitHub OAuth App (callback `https://pve-grafana.<tailnet>.ts.net/login/github`). Only the numeric user ID in `grafana_github_admin_user_id` (`ansible/roles/monitoring_server/defaults/main.yml`) is granted `Admin` and all other GitHub users are refused; the local admin password stays as fallback when GitHub is unavailable.
- `vault_slack_bot_token`: bot token of the Slack App shared with [zabbix](../zabbix/README.md) (scope `chat:write`, bot invited to `#pve-alert`).

## strix (`monitoring_server` role)

Docker Compose project in `/srv/monitoring` (`ansible/roles/monitoring_server/`):

- **VictoriaMetrics**: 1-year retention (`1y`), listening on `192.168.110.5:8428` and `127.0.0.1:8428`.
- **VictoriaLogs**: 90-day retention (`90d`), listening on `192.168.110.5:9428` and `127.0.0.1:9428`.
- **Grafana**: listens on `127.0.0.1:3000` only. Published by a dedicated Tailscale container as its own tailnet node, `https://pve-grafana.<tailnet>.ts.net` (`grafana` is taken by the k8s Grafana). Each service on `strix` gets its own Tailscale container so names do not collide and the host's `tailscaled` (SSH) stays untouched.
  - The initial admin password is generated once into `ansible/artifacts/strix-grafana-admin-password` (gitignored) and only applies on Grafana's first start.
  - Provisioned data sources: VictoriaMetrics (`victoriametrics`) and VictoriaLogs (`victorialogs`). Grafana installs the pinned `victoriametrics-logs-datasource` plugin at startup through `GF_PLUGINS_PREINSTALL_SYNC`.
- **Dashboards**: provisioned read-only into the `"Proxmox"` folder:
  - From grafana.com (`grafana_dashboards` in `ansible/roles/monitoring_server/defaults/main.yml`, pinned revisions): `10347` Proxmox via Prometheus, `1860` Node Exporter Full, `2842` Ceph Cluster. Dashboards with an import-time data source input (`datasource_input`) get it replaced by `victoriametrics`.
  - Local (`ansible/roles/monitoring_server/files/dashboards/*.json`): `"Proxmox logs"` shows the node journals from VictoriaLogs (log volume, warnings and errors, failed logins, a node selector, and a LogsQL search box).

### Alerting

Provisioned read-only in the `"Proxmox"` folder (`templates/alert-rules.yml.j2`, thresholds in `defaults/main.yml`) and sent to Slack (`#pve-alert`):

- **Proxmox and guests**: offline nodes, expected running guests (`grafana_alert_running_guests`), storage usage, and missing `vmagent` metrics or failed local scrapes.
- **Node memory**: absolute available memory headroom and swap-in rate (sized for the nodes' tight VM memory budget).
- **Ceph**: `HEALTH_WARN`, `HEALTH_ERR`, OSD down, pool usage, recurring `BLUESTORE_SLOW_OP_ALERT`, and missing Ceph metrics.
- **Logs**: failed SSH or Proxmox GUI/API logins (`pvedaemon`, `pveproxy`, `sshd`) and missing journal heartbeats.
- General Linux host metrics (CPU, filesystems, temperatures, agent down) and network devices are alerted by [zabbix](../zabbix/README.md) instead.

## Proxmox nodes (`pve_monitoring` role)

Runs on `hod`, `yesod`, and `netzach` (`ansible/roles/pve_monitoring/`):

- **Exporters and `vmagent`**: `node_exporter` (Debian package, `127.0.0.1:9100`), `prometheus-pve-exporter` (PyPI venv in `/opt/prometheus-pve-exporter`, `127.0.0.1:9221`), and `vmagent` (`127.0.0.1:8429`, memory cache capped at `256MiB`).
- **Push architecture**: `vmagent` scrapes the local exporters every 30s and pushes to `strix`. Push is required because the router routes `192.168.20.0/24 -> strix` (`192.168.110.5`) but not `strix -> 192.168.20.0/24`. While `strix` is unreachable, `vmagent` buffers up to `1 GiB` per node in `/var/lib/vmagent` and flushes when `strix` returns.
- **PVE API token**: `prometheus-pve-exporter` uses `prometheus@pve` (`PVEAuditor` on `/`) with token `exporter`. The secret is shown only when the token is created, so the role writes it to `/etc/prometheus/pve.yml` on every node in the same run. If a node lacks that file later (e.g. a new node), the role fails: remove the token (`pveum user token remove prometheus@pve exporter`) and rerun to issue a new one everywhere.
- **PVE cluster metrics**: guests and storage are scraped from every node's exporter (`cluster=1`), distinguished by `instance`.

### Ceph

- Enables the Ceph mgr `prometheus` module and sets `exclude_perf_counters=false` (since Reef, daemon perf counters are left to `ceph-exporter`, which `pveceph` does not deploy; needed for the OSD I/O panels).
- Every node running a mgr (`yesod`, `netzach`) scrapes it locally on `127.0.0.1:9283`.
- A standby mgr answers `/metrics` with an empty 200, so only the active mgr yields data.
- Ceph series carry `instance="ceph"` regardless of which mgr is active; `up{job="ceph"}` keeps a `node` label to tell the two targets apart.

### Logs

- `systemd-journal-upload` (package `systemd-journal-remote`) pushes each node's journal to VictoriaLogs (`http://192.168.110.5:9428/insert/journald`).
- Stream fields are VictoriaLogs' journald defaults (`_MACHINE_ID`, `_HOSTNAME`, `_SYSTEMD_UNIT`).
- The uploader saves its cursor in `/var/lib/systemd/journal-upload/state`. While `strix` is down it exits and restarts every minute at most (the drop-in `retry.conf` sets `StartLimitIntervalSec=0` to lift systemd's start limit), then resumes from the cursor so the local journal acts as the buffer.
- The first start uploads the whole local journal.
- A `journal-heartbeat.timer` logs an `alive` entry every 5 minutes (`SYSLOG_IDENTIFIER=journal-heartbeat`) so Grafana's `"Logs missing"` alert detects stalled uploads without tripping on quiet nodes.

## Versions

Image, `vmagent`, `prometheus-pve-exporter`, plugin, and dashboard versions are pinned in `ansible/roles/monitoring_server/defaults/main.yml` and `ansible/roles/pve_monitoring/defaults/main.yml` (see [ansible/README.md](../../README.md#versions)):

- VictoriaMetrics and `vmagent` are grouped into one Renovate PR.
- `vmagent`'s archive is checked against the release's `_checksums.txt`, so bumping the version needs no checksum update.
- Keep the `{ id: ..., revision: ..., file: ...` order in `grafana_dashboards` that the regex manager in `renovate.json` expects.

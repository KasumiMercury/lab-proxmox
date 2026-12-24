# lab-proxmox

## Environment Variables
- `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`: S3 backend credentials
- `PM_API_URL`: e.g. `https://pve.example:8006/api2/json`
- `PM_API_TOKEN_ID` / `PM_API_TOKEN_SECRET`: Proxmox token pair (or use `PM_USER` / `PM_PASS`)

- `AWS_ENDPOINT_URL_S3`: S3-compatible endpoint (Cloudflare R2: `https://<account_id>.r2.cloudflarestorage.com`)

- `ANSIBLE_PRIVATE_KEY_FILE`, `ANSIBLE_REMOTE_USER`: override defaults when running Ansible tasks

## Workflow
1. `task tf:plan TF_ENV=test`
2. `task tf:apply TF_ENV=test`
3. `task ans:inventory TF_ENV=test`
4. `task ans:ping TF_ENV=test`
5. `task ans:run TF_ENV=test`
6. `task tf:destroy TF_ENV=test`

`task deploy TF_ENV=test` runs steps 2, 3 and 5 in one go. Every Terraform-backed task depends on `tf:init`, which runs once per invocation.

Ansible tasks (`ans:ping`, `ans:run`, `ans:setup`, `deploy`) also depend on `ssh:agent`, which makes sure the VM SSH key is loaded in an ssh-agent:
- If the shell already has an agent (`SSH_AUTH_SOCK`), the key is added there. Otherwise an agent is started on a fixed socket (`~/.ssh/lab-proxmox-agent.sock`) that all tasks share, so the passphrase is asked once per boot, not per task
- Key path: `SSH_KEY_FILE` (default `~/.ssh/id_ed25519`; `ANSIBLE_PRIVATE_KEY_FILE` is honored as well). Put the matching `.pub` next to it, or the task derives it once
- `task ssh:agent-stop` stops the fixed-socket agent. Skipped automatically when `ANSIBLE_USE_PASSWORDS=true`

Short aliases (`task --list` shows all): `tf:init` `tf:plan` `tf:apply` `tf:destroy` `tf:output` `tf:passwords` `ans:inventory` `ans:ping` `ans:run` `ans:setup` `ans:hostvars-secrets` `ssh:key` `pve:snippet` `pve:talos-template` `argocd:password` `argocd:port-forward`

## Kubernetes (k8s environment)
The k8s environment is a Talos Linux cluster: `k8s-hod` is the control plane (it also runs workloads), `k8s-netzach` and `k8s-yesod` are workers. Terraform creates the VMs and configures Talos; there is no Ansible and no SSH on the nodes (use `talosctl`).
- Root module: `terraform/environments/k8s` (`k8s.auto.tfvars`) calls `terraform/modules/talos_cluster`, which clones the VMs from the template `talos-template`, applies the machine configs over the Talos API (the clones boot into maintenance mode with the static IP from the cloud-init drive), bootstraps etcd and returns the kubeconfig and talosconfig. Exactly one node has `role = "controlplane"`; the API endpoint is its address
- Versions: `talos_version`, `kubernetes_version` and `schematic_id` in `k8s.auto.tfvars` (Talos v1.14.2, Kubernetes 1.37.1). The schematic is the Image Factory schematic with the `siderolabs/qemu-guest-agent` extension; the template and the installer image both come from it
- Machine config patches: `terraform/modules/talos_cluster/patches/` (`common.yaml.tftpl` for every node, `controlplane.yaml`). They disable Flannel and kube-proxy (Cilium replaces both), set the pod and Service subnets (`10.1.0.0/16` / `10.152.183.0/24`; Talos' default Service CIDR overlaps the Gateway LB pool in lab-argo), stop CoreDNS from forwarding to the host DNS (it breaks Cilium's eBPF host routing), ship the service and kernel logs to Alloy on `127.0.0.1:6050/6051`, expose the controller-manager, scheduler and etcd metrics, and enforce no Pod Security level (as on MicroK8s; the CSI node plugins, Alloy and the Tailscale proxies need host access)
- VM settings follow the Talos Proxmox guide: VirtIO SCSI (not "single"), ballooning off, CPU type `x86-64-v3` (some images such as ceph-csi 3.18 need it), QEMU guest agent on
- Ceph RBD volumes use the kernel client (krbd): Talos 1.14.1+ carries the backport for the aes256k cephx keys that Ceph 19.2.6+ issues
- Cilium chart pin and values live in `cilium/` (`version.yaml`, `values.yaml`), a git submodule of [lab-cilium](https://github.com/KasumiMercury/lab-cilium) shared with the ArgoCD repo; run `git submodule update --init` after cloning. See `cilium/README.md` for the contract
- Memory (`memory` in `k8s.auto.tfvars`): k8s-hod and k8s-netzach 10240 MB, k8s-yesod 6144 MB
- `terraform/environments/k8s-test` is a single-node cluster on yesod (VM 919, `192.168.110.199`) with the same module and patches, for trying changes first. Destroy it when done

### Template
`task proxmox:talos-template` creates the template (VM 9001, `talos-template`) on the shared storage `ceph-rbd` from the Image Factory nocloud image, through root SSH to hod. It does nothing when VM 9001 exists; to move to a new Talos version or schematic, delete the template, run the task with `TALOS_VERSION=` / `SCHEMATIC=`, and update `k8s.auto.tfvars`. Running nodes are upgraded with `talosctl upgrade --image factory.talos.dev/nocloud-installer/<schematic>:<version>` instead.

The template lives on RBD rather than `strix0`: the Telmate provider reuses a file storage's volume name (`<vmid>/<file>.raw`) when it moves the clone to `local-lvm`, and fails.

### Setup
Prerequisites:
- [lab-argo](https://github.com/KasumiMercury/lab-argo): Argo CD reads it from GitHub, not from a local checkout. Clone it next to this repository (`../lab-argo`) with `--recurse-submodules`
- The NAS export `192.168.110.5:/nfs/k8s` allows the k8s VM subnet `192.168.110.0/24` with `no_root_squash` (backs the `nfs-csi` StorageClass in lab-argo)
- Tools from `mise.toml` (`talosctl`, `helm`, `yq`, `kubectl`), and the environment variables above

Steps (from this repository unless noted):
1. `git submodule update --init` (checks out `cilium/`; the bootstrap reads the Cilium pin and values from it)
2. `task proxmox:talos-template` (once)
3. `task tf:plan TF_ENV=k8s`, then `task tf:apply TF_ENV=k8s`: creates the VMs, installs Talos and bootstraps etcd. The nodes stay NotReady until Cilium runs
4. `task k8s:bootstrap TF_ENV=k8s`: writes `ansible/artifacts/k8s.kubeconfig` and `k8s.talosconfig` (`task k8s:config`), then runs `kubernetes/bootstrap.sh`: Gateway API CRDs, Cilium, the CoreDNS spread across nodes (`kubernetes/coredns-spread.yaml`; Talos only prefers separate nodes, so both replicas would sit on the first Ready node), and Argo CD (`kubernetes/argocd.yaml`, chart pin and bootstrap values). Each step is skipped when its result exists, so it can be rerun. `SEALED_SECRETS_KEY=<file>` applies an exported sealed-secrets key before Argo CD starts, so the SealedSecrets committed in lab-argo decrypt without resealing
5. Check the cluster:
   ```bash
   export KUBECONFIG=$PWD/ansible/artifacts/k8s.kubeconfig TALOSCONFIG=$PWD/ansible/artifacts/k8s.talosconfig
   kubectl get nodes -o wide                                  # all three Ready
   talosctl -n 192.168.110.181 health
   kubectl -n kube-system exec ds/cilium -- cilium-dbg status | grep KubeProxyReplacement   # True
   ```
6. In lab-argo: `task bootstrap` (applies the root app-of-apps `bootstrap/root.yaml`; lab-argo's Taskfile uses the same kubeconfig by default). `task argocd:password TF_ENV=k8s` prints the initial admin password, `task argocd:port-forward TF_ENV=k8s` exposes the UI at `http://localhost:8080`; on the tailnet it is at `https://argocd.<tailnet>.ts.net`
7. Without a restored key, seal the credentials again in lab-argo once `sealed-secrets` is Healthy (`task seal:*`, see its README)

### Off the LAN (through hod)
The Talos host firewall admits the Talos API and the Kubernetes API from the cluster and `admin_cidrs` (the admin LAN, the tailnet and hod `192.168.20.10`). Away from the LAN, kubectl reaches the API through an SSH SOCKS proxy on hod over the tailnet, and talosctl through a local forward of the Talos API:
```bash
task k8s:tunnel                     # ssh -N -D 127.0.0.1:1080 -L 127.0.0.1:50000:192.168.110.181:50000 root@hod; keep it running
export KUBECONFIG=$PWD/ansible/artifacts/k8s.hod.kubeconfig TALOSCONFIG=$PWD/ansible/artifacts/k8s.talosconfig
kubectl get nodes
talosctl -e 127.0.0.1 -n 192.168.110.181 health
```
`k8s.hod.kubeconfig` is `k8s.kubeconfig` with `proxy-url: socks5://127.0.0.1:1080`; `task k8s:config` writes both (`task k8s:hod-config` alone derives it from an existing kubeconfig). `PORT=` changes the SOCKS port for both tasks. talosctl ignores the SOCKS proxy, hence the forward; the workers (`-n 192.168.110.182`) are reached through the control plane's apid. `TALOS_ENDPOINT=` forwards another control plane (k8s-test: `192.168.110.199`).

Node logs: `talosctl -n <ip> logs kubelet` (also `etcd`, `containerd`, `dmesg`), or in Grafana as `{namespace="talos"}`. A shell on a node: `kubectl debug node/<name> -it --profile=sysadmin --image=nicolaka/netshoot` (the host filesystem is under `/host`; Talos has no shell of its own).

## NixOS and Debian containers (test environment)
The containers move from Ubuntu 24.04 to NixOS (`gnosis`, `athanor`) and Debian 13 (`chokmah`, `kether`, `binah`, `chesed`). Two containers in the test environment try both first: `test-nixos` (VMID 911, yesod) and `test-debian` (VMID 912, hod).
1. `task pve:lxc-templates`: downloads both templates to `strix0` (the NixOS one is a pinned Hydra build, checked by SHA-256)
2. `task tf:plan TF_ENV=test`, then `task tf:apply TF_ENV=test`
3. NixOS: `task nixos:rebuild TF_ENV=test HOST=test-nixos`. The configuration is the flake in `nixos/`; it is evaluated on this machine and built in the container, so an arm64 Mac needs no Linux builder. `ACTION=test` activates without making it the boot default. Go back one generation with `task nixos:rebuild TF_ENV=test HOST=test-nixos -- --rollback`, or with `nixos-rebuild switch --rollback --no-reexec` in the container (the system only, not the data)
4. Debian: `task ans:run TF_ENV=test -- --limit test-debian`. Always pass `--limit`: the baseline role uses apt and fails on NixOS

The LXC module sets `prevent_destroy`, so removing a test container takes `terraform state rm 'module.proxmox_lxc["<key>"]'` and `pct destroy <vmid>` on its node, plus its entries in the tfvars and credentials.

## Samba (samba environment)
`task tf:apply TF_ENV=samba` creates the unprivileged NixOS LXC `gnosis` (VMID 111) on yesod, and `task nixos:rebuild TF_ENV=samba HOST=gnosis` sets up Samba (`nixos/modules/samba.nix`). Do not use `task deploy` or `task ans:run` here: the role `samba` is for the former Ubuntu container and fails on NixOS.
- The share `[shared]` is `/mnt/monad`, a storage backed mount point (`mp0`) on `monad`, yesod's local HDD, so the container cannot move to another node
- Containers are declared in `containers` (`<env>.auto.tfvars`) with credentials in `credentials_ct` (`<env>_credential.auto.tfvars.json`). They log in as `root` with the keys in `ssh_key`
- Destroying a container deletes every volume it owns, share data included. The LXC module sets `prevent_destroy` and the Proxmox `protection` flag; remove both on purpose before tearing one down
- `ostemplate`, `password` and `ssh_public_keys` are only applied at creation (later changes are ignored)
- Mount points are excluded from vzdump backups unless `backup = true` is set in `mountpoints`
- Samba passwords and the machine SID are not in the flake: they are in `passdb.tdb` / `secrets.tdb` in `/var/lib/samba/private`. A new container needs both files copied from the old one while Samba is stopped, and the same hostname, because the SID is stored under it

## Nextcloud (nextcloud environment)
`task tf:apply TF_ENV=nextcloud` creates the unprivileged NixOS LXC `athanor` (VMID 112) on yesod, and `task nixos:rebuild TF_ENV=nextcloud HOST=athanor` sets up Nextcloud with nginx, PHP-FPM, PostgreSQL and Redis (`nixos/modules/nextcloud.nix`). Do not use `task deploy` or `task ans:run` here: the role `nextcloud` is for the former Ubuntu container and fails on NixOS.
- It is reached only through `tailscale serve` as `https://athanor.<tailnet>.ts.net`; nginx listens on localhost. The serve settings and the node identity are in `/var/lib/tailscale`, not in the flake
- `config/` and `data/` live in `/mnt/monad/nextcloud` on `mp0` (`monad`), bind mounted to `/var/www/html` because the database refers to that path. The code comes from the Nix store, and the database is on the root disk
- Nextcloud is updated with `nix flake update` in `nixos/` and a rebuild, which runs `occ upgrade` on its own. Take a snapshot first (`pct snapshot 112 <name>` on yesod): going back a NixOS generation does not undo the database upgrade. Change `package` one major version at a time

## Immich (immich environment)
`task deploy TF_ENV=immich` creates the unprivileged LXC `chokmah` (VMID 115) on yesod and runs Immich with Docker Compose in `/opt/immich` (`ansible/playbooks/setup-immich.yml`, role `immich`).
- Photos and videos (`UPLOAD_LOCATION`) live on `/mnt/monad/immich`, a 500GB mount point on `monad`, so the container stays on yesod. PostgreSQL (`/var/lib/immich/postgres`) and the Docker images stay on the rootfs (`local-lvm`)
- `docker-compose.yml` is downloaded from the release named by `immich_version`; the server listens on `127.0.0.1:2283` only and is published to the tailnet (not the internet) by `tailscale serve` as `https://chokmah.<tailnet>.ts.net`
- The database password is generated once into `/opt/immich/db_password` on the container
- Tailscale login is manual: `tailscale up --advertise-tags=tag:container` in the container, then rerun the role
- Off the LAN: `task ans:run TF_ENV=immich -- --ssh-common-args='-o ProxyJump=root@hod'`

## Arcane (arcane environment)
`task deploy TF_ENV=arcane` creates three unprivileged LXCs and runs [Arcane](https://getarcane.app/docs/get-started/lxc-container) with Docker Compose in `/opt/arcane` (`ansible/playbooks/setup-arcane.yml`, role `arcane`).
- `kether` (VMID 116, hod, `192.168.110.37`, role `manager`): the Arcane manager. The UI is published to the tailnet (not the LAN) by `tailscale serve` as `https://kether.<tailnet>.ts.net`, which is also `ARCANE_APP_URL`. Port 3552 stays published on the LAN for the agents only: the PVE guest firewall of CT 116 (`pve_firewall_guests` in the `pve_firewall` role, `task pve:firewall`) admits 3552 from binah and chesed, SSH and ping from the `management` ipset, and Tailscale's UDP 41641, and drops the rest. hod reaches 192.168.110.0/24 through `vmbr100` (untagged), yesod and netzach through `vmbr0` with tag 100
- `binah` (VMID 117, yesod, `192.168.110.38`) and `chesed` (VMID 118, netzach, `192.168.110.39`), role `agent`: Arcane agents. An agent opens no port; it connects to the manager (`ARCANE_MANAGER_API_URL`), and the manager manages each agent's Docker as its own environment. Only the agents are spread over the nodes; there is one manager
- A Docker container in an LXC mounts its own procfs and sees the node's memory and CPUs, not the LXC's. The manager therefore bind-mounts the lxcfs files of the LXC (`/proc/meminfo`, `stat`, `cpuinfo`, `loadavg`, `swaps`, `uptime`); the agents mount the LXC's whole `/proc`, as in the Arcane LXC guide
- The manager's encryption key is generated once into `/opt/arcane/.env`. `arcane_version` pins both images
- First login: user `arcane`, the password is in `/var/lib/docker/volumes/arcane_arcane-data/_data/initial-admin-password` on kether. The manager asks for a new password before anything else (the API answers 403 until then)
- Tailscale login is manual: `tailscale up --advertise-tags=tag:container` on kether, then rerun the role
- Telemetry: the manager and the agents export metrics, traces and logs over OTLP/HTTP (`OTEL_*` variables, `host.name` = container name) to an OpenTelemetry Collector on kether (`otel/opentelemetry-collector`, host network, port 4318; the guest firewall admits it from binah and chesed). The Collector forwards them to the cluster's Alloy at `https://otel.<tailnet>.ts.net` (lab-argo) through the HTTP proxy of kether's tailscaled (`--outbound-http-proxy-listen=127.0.0.1:1055`), since a userspace-networking tailscaled gives the other processes no route to the tailnet. They land in VictoriaMetrics (`arcane_*`), Loki (`service_name="arcane"`) and Tempo (`resource.service.name=arcane`). The Collector exists only once kether is logged in to Tailscale. Its own counters are on `127.0.0.1:8888/metrics` on kether
- Agents start only after they have a token: create one in Agents → Enrollment Tokens (Max Uses 2 covers both), then `task ans:run TF_ENV=arcane -- --limit arcane_agent --tags arcane -e arcane_agent_token=<token>`. The token is written to `/opt/arcane/.env` on the agents; once enrolled, the agent keeps its identity in its data volume
- Off the LAN: `task ans:run TF_ENV=arcane -- --ssh-common-args='-o ProxyJump=root@hod'`

## Monitoring (Proxmox nodes and strix)
`task monitoring:setup` runs `ansible/playbooks/setup-monitoring.yml` against the static inventory `ansible/inventory/hosts.yml` (Proxmox nodes as root, the NAS strix as `mercury` over Tailscale; it asks for strix's sudo password).
- strix (role `monitoring_server`): Docker Compose project `/srv/monitoring` with VictoriaMetrics (retention 1y, listening on `192.168.110.5:8428` and `127.0.0.1:8428`), VictoriaLogs (retention 90d, `192.168.110.5:9428` and `127.0.0.1:9428`), Grafana and a Tailscale container. Grafana listens on localhost only and is published by the Tailscale container as its own tailnet node, `https://pve-grafana.<tailnet>.ts.net` (`grafana` is the k8s Grafana). Each service on strix gets its own Tailscale container, so names do not collide and the host's tailscaled (SSH) is left alone. The VictoriaMetrics and VictoriaLogs data sources are provisioned (uids `victoriametrics`, `victorialogs`); Grafana installs the VictoriaLogs plugin (`victoriametrics-logs-datasource`, pinned) at startup through `GF_PLUGINS_PREINSTALL_SYNC`. The initial admin password is generated into `ansible/artifacts/strix-grafana-admin-password` (gitignored) and only applies on Grafana's first start
- The Tailscale containers log in with an OAuth client (scope `auth_keys`, tag `tag:strix`) whose secret is `vault_tailscale_oauth_client_secret` in `ansible/inventory/host_vars/strix/secrets.sops.yaml` (see Secrets). The tailnet policy needs `tag:strix` in `tagOwners`. Node state is kept in `/srv/monitoring/tailscale/state`, so the secret is only used for the first login
- Proxmox nodes (role `pve_monitoring`): node_exporter (Debian package, `127.0.0.1:9100`), prometheus-pve-exporter (PyPI venv in `/opt/prometheus-pve-exporter`, `127.0.0.1:9221`) and vmagent (`127.0.0.1:8429`). vmagent scrapes the local exporters every 30s and pushes to strix. Push, because the router routes 192.168.20.0/24 → strix but not strix → 192.168.20.0/24. While strix is unreachable vmagent buffers up to 1 GiB per node in `/var/lib/vmagent` and sends it later
- Logs: `systemd-journal-upload` (package `systemd-journal-remote`) pushes each node's journal to VictoriaLogs (`http://192.168.110.5:9428/insert/journald`). Stream fields are VictoriaLogs' journald defaults (`_MACHINE_ID`, `_HOSTNAME`, `_SYSTEMD_UNIT`). The uploader saves its cursor in `/var/lib/systemd/journal-upload/state`; while strix is down it exits and is restarted every minute at most (the drop-in `retry.conf` lifts the start limit), then resumes from the cursor, so the local journal is the buffer. The first start uploads the whole local journal
- The exporter uses the API user `prometheus@pve` (PVEAuditor on `/`) with token `exporter`. The secret is shown only when the token is created, so the role writes it to `/etc/prometheus/pve.yml` on every node in the same run. If a node lacks that file later (e.g. a new node), the role fails: remove the token (`pveum user token remove prometheus@pve exporter`) and re-run to issue a new one everywhere
- Ceph: the role enables the mgr `prometheus` module and every node with a mgr (yesod, netzach) scrapes it locally. A standby mgr answers `/metrics` with an empty 200, so only the active one yields data. Ceph series carry `instance="ceph"` regardless of which mgr is active; `up{job="ceph"}` keeps a `node` label to tell the two targets apart
- PVE cluster metrics (guests, storage) come from every node's exporter (`cluster=1`), distinguished by `instance`
- Versions of the images, vmagent and prometheus-pve-exporter are in the role defaults with a `# renovate: datasource=... depName=...` comment above them, picked up by the regex manager in `renovate.json`. VictoriaMetrics and vmagent are grouped into one PR. The dashboard revisions in `grafana_dashboards` and the VictoriaLogs plugin version are tracked through custom datasources for the grafana.com API (keep the `{ id: ..., revision: ..., file: ...` order the regex expects). The same `# renovate:` comments work in any role defaults (e.g. `argocd_chart_version`). vmagent's archive is checked against the release's `_checksums.txt`, so bumping the version is enough
- The mgr also exports daemon perf counters (`exclude_perf_counters=false`; since Reef they are left to ceph-exporter, which pveceph does not deploy), for the OSD I/O panels
- Dashboards (`grafana_dashboards` in the role defaults) are downloaded from grafana.com at pinned revisions and provisioned read-only into the "Proxmox" folder: 10347 Proxmox via Prometheus, 1860 Node Exporter Full, 2842 Ceph Cluster. Dashboards with an import-time data source input (`datasource_input`) get it replaced by the VictoriaMetrics data source. Dashboards kept in the role (`files/dashboards/*.json`) go to the same folder: "Proxmox logs" shows the node journals from VictoriaLogs (log volume, warnings and errors, failed logins, a node selector and a LogsQL search box)

## Zabbix (strix)
`task zabbix:setup` runs `ansible/playbooks/setup-zabbix.yml` (role `zabbix_server`) against strix in the static inventory `ansible/inventory/hosts.yml` (asks for strix's sudo password).
- Docker Compose project `/srv/zabbix`: TimescaleDB (PostgreSQL 17), Zabbix server, frontend (nginx, `127.0.0.1:8080`), agent 2 and a Tailscale container that publishes the frontend as `https://zabbix.<tailnet>.ts.net` (same OAuth client and `tag:strix` as Grafana). The server creates the schema on its first start and, with `ENABLE_TIMESCALEDB=true`, turns history and trends into hypertables. timescaledb-tune sizes PostgreSQL for `timescaledb_tune_memory` (1 GB) when the database is created; `max_connections` is overridden on the command line (`timescaledb_max_connections`, 100), because the tune caps it at 25 for that size and the Zabbix server alone needs about 30
- Secrets in `ansible/inventory/host_vars/strix/secrets.sops.yaml`: `vault_zabbix_db_password`, `vault_zabbix_admin_password` (set on `Admin` through the API on the first run, when `Admin` / `zabbix` still works) and `vault_zabbix_snmp_community` (global secret macro `{$SNMP_COMMUNITY}`)
- The built-in host "Zabbix server" is pointed at the agent container (`zabbix-agent`). It sees the container's file systems and interfaces, not strix's
- Network devices are `zabbix_snmp_hosts` in the role defaults (SNMPv2c, host group "Network devices", templates shipped with Zabbix). The role creates missing hosts and keeps their SNMP interface, group and templates in line; anything else set in the UI is kept. The Cisco 891FJ is polled at `192.168.110.1` (template "Cisco IOS by SNMP"). The AT-x210-16GT is polled at its management address `192.168.10.2` (template "Network Generic Device by SNMP"). The 891FJ runs a zone-based firewall (Vlan100 = zone SERVER, Vlan10 = MANAGEMENT) and only the zone-pair SERVER-to-MANAGEMENT (ACL `ACL-SERVER-TO-MGMT-MONITOR`: SNMP and ping from 192.168.110.5 to 192.168.10.2) lets strix reach the switch; the router itself is in the self zone and answers directly
- Own templates in `ansible/roles/zabbix_server/files/templates` (`zabbix_own_templates`) are imported through the API when `configuration.importcompare` reports a difference; templates in `zabbix_removed_templates` are deleted (with what they created on the hosts). Hosts in `zabbix_snmp_hosts` can set host macros (`macros`)
  - 891FJ: no temperature sensor values (`ciscoEnvMonPresent` = cAccessMon; the CISCO-ENVMON-MIB temperature rows have empty descriptions and value 0, the entity sensor MIBs are empty, `show environment` only says "normal"). "Cisco IOS by SNMP" still discovers the rows and watches their state (warning / critical triggers); the host macro `{$TEMP_CRIT_LOW}` = -273 silences its "Temperature is too low" for the 0 °C values
  - AT-x210: "Allied Telesis AlliedWare Plus environment by SNMP" reads AT-ENVMONv2-MIB: temperature (value, upper threshold, status), voltages (value, status). High on out-of-range status, Warning within `{$AT.TEMP.WARN.MARGIN}` (10 °C) of the upper threshold
- SNMP on the devices is configured by hand, read-only and limited to strix, with the community from the sops file (`sops decrypt --extract '["vault_zabbix_snmp_community"]' ansible/inventory/host_vars/strix/secrets.sops.yaml`):
  - Cisco IOS: `access-list 99 permit 192.168.110.5` / `snmp-server community <community> RO 99`
  - AlliedWare Plus: `snmp-server` / `snmp-server community <community> ro <access-list>` with a standard access list that permits only 192.168.110.5
- Proxmox nodes (role `zabbix_agent`, second play of the playbook): Zabbix agent 2 from the official repository (`zabbix_agent_series`, keep it in step with `zabbix_version`) and lm-sensors. Active checks only, because the router lets 192.168.20.0/24 reach strix but not the reverse: the agents connect to the server's trapper port, published on `192.168.110.5:10051`. The server role registers every host of the inventory group `pve` in "Hypervisors" without interfaces, with "Linux by Zabbix agent active" (the Proxmox and Ceph side stays in VictoriaMetrics / Grafana) and "Linux lm-sensors by Zabbix agent active". `{$NET.IF.IFNAME.NOT_MATCHES}` also drops the guest and firewall interfaces (`tap`, `fwbr`, `fwpr`, `fwln`). No encryption between agent and server for now
- lm-sensors template: the user parameter `lmsensors.json` returns `sensors -j` (stderr dropped). Discovery keeps every `temp*_input` above -273 °C and takes the chip's `_max` / `_crit` as thresholds when they are within 0-200 °C (NVMe sub-sensors report 65261 °C). High above crit, Warning above max, or above `{$LMSENSORS.TEMP.WARN}` (80 °C, context `<chip>/<sensor>`) for sensors without a max
- Versions: `timescaledb_version` and `zabbix_version` in the role defaults (`# renovate:` comments). Zabbix tags are `ubuntu-x.y.z` (regex versioning in `renovate.json`). TimescaleDB updates wait for approval on the Dependency Dashboard, because Zabbix only accepts the TimescaleDB versions in its requirements (7.4: 2.13–2.32); the PostgreSQL major in the tag (`-pg17`) cannot be changed in place

## Terraform Layout
- `terraform/shared/`: backend, providers, root module (`main.tf`), variables. Shared by every environment
- `terraform/environments/<env>/`: symlinks to `shared/*.tf` plus `<env>.auto.tfvars`, `<env>_credential.sops.json` (sops-encrypted tfvars), `.terraform.lock.hcl`. `k8s` has its own root module for Talos (`terraform/modules/talos_cluster`), and `k8s-test` links to it
- VMs get the Proxmox tags `<env>` (directory name), their `role` (if set) and `terraform`
- State key is set at init: `terraform init -backend-config="key=proxmox/<env>/terraform.tfstate"` (`task terraform:init` does this)
- Backend is Cloudflare R2 (S3-compatible); endpoint and credentials come from `AWS_*` env vars
- To add an environment: create the directory, symlink the four `shared/*.tf` files, add tfvars. On Windows enable `git config core.symlinks true` before checkout

## Settings
- `TF_ENV`: environment name (`test`, `k8s`, `k8s-test`). Default `test`
- `ANSIBLE_USE_PASSWORDS`: write passwords into inventory (default `false`)
- `SSH_KEY_FILE` / `ANSIBLE_PRIVATE_KEY_FILE`: SSH private key loaded by `ssh:agent`, e.g. `~/.ssh/id_ed25519`
- Inventory output: `ansible/inventory/<env>.ini`
- Playbook: `ansible/playbooks/setup.yml`. If `ansible/playbooks/setup-<env>.yml` exists it is used instead (override with `ANSIBLE_PLAYBOOK=...`)
- Cloud-init: Proxmox generates user-data from Terraform (`ciuser` / `cipassword` / `sshkeys`). On Ubuntu cloud images that user gets passwordless sudo and key-only SSH by default, so no snippet is needed for the default (key-based) Ansible flow
- To allow SSH password auth (needed for `ANSIBLE_USE_PASSWORDS=true`), attach `ansible/cloudinit-snippets/password-auth.yml` as vendor-data. Upload it once with `task pve:snippet HOST=user@hod` (goes to the shared NFS storage `strix0`, which has the `snippets` content type enabled, so all nodes see it), then set in `terraform/environments/<env>/*.auto.tfvars`:
  ```hcl
  cloudinit_vendor_snippet = "strix0:snippets/password-auth.yml"
  ```


## SSH
- `ANSIBLE_SSH_ARGS`: disable host key checking
  ```bash
  export ANSIBLE_SSH_ARGS='-o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no'
  ```

## Secrets
- Every secret is a `*.sops.*` file encrypted with [sops](https://github.com/getsops/sops) to the age keys in `.sops.yaml`: the primary key in `~/.config/sops/age/keys.txt` (sops' default location) and a backup key kept offline and in Vaultwarden
- Edit in place: `sops terraform/environments/<env>/<env>_credential.sops.json` / `sops ansible/inventory/host_vars/strix/secrets.sops.yaml`
- Terraform: `tf:plan` / `tf:apply` / `tf:destroy` decrypt `<env>_credential.sops.json` into a FIFO and pass it as `-var-file`, so no plaintext is written. Environments without one (`k8s`, `k8s-test`) run plain terraform
- Ansible: the `community.sops.sops` vars plugin (`ansible.cfg`) decrypts `inventory/{host,group}_vars/**/*.sops.yaml` when the inventory loads. `sops` must be on `PATH` (mise installs it)
- `task ansible:hostvars-secrets-generate TF_ENV=test` → `ansible/inventory/host_vars/<vm>/secrets.sops.yaml` (`ansible_password` / `ansible_become_password` from the Terraform outputs)
- After adding or removing a key in `.sops.yaml`: `task secrets:updatekeys`
- No-password inventory: `ANSIBLE_USE_PASSWORDS=false task ansible:generate-inventory TF_ENV=test`

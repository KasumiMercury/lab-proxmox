# pve

Proxmox node tuning, datacenter and guest firewall rules, and shared VM/LXC templates and cloud-init snippets on `hod` (`192.168.20.10`), `yesod` (`192.168.20.20`), and `netzach` (`192.168.20.30`).

## Commands

Run from the repository root (or without the `pve:` prefix from this directory):

```bash
task pve:setup                           # runs ansible/playbooks/setup-pve.yml (-- --check --diff for a dry run)
task pve:firewall                        # runs ansible/playbooks/setup-pve-firewall.yml (keep a console or tailnet at hand)
task pve:talos-template                  # creates VM 9001 (talos-template) on ceph-rbd (no-op if it exists)
task pve:lxc-templates                   # downloads Debian 13 and NixOS LXC templates to strix0 (no-op if they exist)
task pve:snippet HOST=user@hod           # copies password-auth.yml to /mnt/pve/strix0/snippets/
```

`pve:setup` and `pve:firewall` use the static inventory `ansible/inventory/hosts.yml` (group `pve`, SSH as `root`) and depend on `ssh:agent`. Extra `ansible-playbook` flags can be passed after `--`.

## Node tuning

`task pve:setup` runs `ansible/playbooks/setup-pve.yml`:

### SSH hardening and security updates

Role `pve_hardening` (all `pve` nodes; settings in `ansible/roles/pve_hardening/tasks/main.yml` and `defaults/main.yml`):

- Restricts SSH to key-only authentication via `/etc/ssh/sshd_config.d/10-hardening.conf` and validates with `sshd -t` before reloading. Debian reads the first occurrence of each keyword and includes `sshd_config.d/*.conf` at the top, so this drop-in overrides the stock `PermitRootLogin yes`. Root keeps key login because PVE uses it between nodes.
- Fetches SSH public keys from `pve_hardening_github_keys_url` and syncs them into cluster-shared `/etc/pve/priv/authorized_keys` (`run_once`).
- Configures `unattended-upgrades` for Debian security updates only (`/etc/apt/apt.conf.d/52unattended-upgrades-local` uses `#clear` to drop the stock origins pattern, which also includes Debian stable point releases; automatic reboots stay off). Proxmox and Ceph packages stay manual (`apt full-upgrade`).

### Ceph config

Role `pve_ceph_config` (all `pve` nodes; options in `ansible/roles/pve_ceph_config/defaults/main.yml`):

- Applies the cluster-wide Ceph config database options in `pve_ceph_config` via `ceph config set` (`run_once`):
  - Disables insecure global ID reclaim.
  - Caps `osd_memory_target` at 2 GiB so each OSD fits beside the k8s VMs (the 4 GiB default overcommits every node).
  - Shortens `bluestore_slow_ops_warn_lifetime` from the 24-hour default: a single kv commit over 5s raises `BLUESTORE_SLOW_OP_ALERT`, and brief stalls during Prometheus compactions would otherwise keep the warning active all day (slow ops are still logged to `/var/log/ceph/ceph-osd.N.log`).
  - Caps monitor memory and RocksDB cache size.
- Removing an entry from `pve_ceph_config` does not reset it on the cluster; run `ceph config rm <who> <option>`. `osd_mclock_max_capacity_iops_ssd` (measured by each OSD at first start) and `mgr/prometheus/exclude_perf_counters` (managed by `pve_monitoring`) are left out on purpose.
- Disables unused mgr modules listed in `pve_ceph_mgr_disabled_modules`.
- On nodes running a Ceph mon, ensures `/var/log/ceph/ceph-mon.<hostname>.log` is owned by `ceph:ceph` and reopens it.

### SATA link power

Role `pve_sata_power` (all `pve` nodes; policy in `ansible/roles/pve_sata_power/defaults/main.yml`):

- Keeps SATA links out of power saving (`max_performance`) across reboots (`/etc/udev/rules.d/60-sata-lpm.rules`) and immediately via sysfs.

### Tailscale

Role `pve_tailscale` (`hod` only):

- Only `hod` joins the tailnet, serving as the management path when the LAN is unavailable; `yesod` and `netzach` stay off the tailnet.
- Installs `tailscale` from Tailscale's Debian apt repository (unpinned; updates itself) and starts `tailscaled`.
- Manual login on `hod` (then disable key expiry in the Tailscale admin console):
  ```bash
  tailscale up --accept-dns=false
  ```

### NVMe power states

Role `pve_nvme_power` (`hod` only; latency limit in `ansible/roles/pve_nvme_power/defaults/main.yml`):

- Limits NVMe APST max exit latency on the kernel command line (`/etc/default/grub.d/nvme-power.cfg`, triggers `update-grub`) and immediately via sysfs, ruling out PS3 (1.2 ms) and PS4 (8 ms).
- Reason: `hod`'s Samsung 970 EVO Plus carries the `k8s-hod` control plane VM. With APST enabled it dropped to PS4 after 100 ms idle and took ~8 ms to wake, putting ~10% of etcd's WAL fsyncs at 8–16 ms.

### iGPU render node passthrough

Role `pve_lxc_render_node` (`yesod` only; device in `ansible/roles/pve_lxc_render_node/defaults/main.yml`):

- Passes `/dev/dri/renderD128` into CT 115 (`chokmah`, [immich](../../../terraform/environments/immich/README.md)) as `dev0` using the container's `render` GID (`pct set`), and reboots the container (`pct reboot`) when changed.

## Firewall

`task pve:firewall` runs `ansible/playbooks/setup-pve-firewall.yml` (role `pve_firewall`) on `hod`.

**Warning**: A mistake in firewall rules can lock out SSH and the Proxmox GUI. Keep a local console or the tailnet at hand when changing rules. For a staged rollout, keep other nodes' host firewalls off first, verify access, then rerun without the override:

```bash
task pve:firewall -- -e '{"pve_firewall_disabled_nodes": ["yesod", "netzach"]}'
```

How it works (`ansible/roles/pve_firewall/defaults/main.yml` and `templates/`):

- `/etc/pve` is `pmxcfs` (cluster-shared), so one node writes every file. `pmxcfs` refuses the `chmod`/`utime` calls Ansible's file modules make even with `unsafe_writes`, so the role compares current contents first and pipes changes with `cat >`.
- Host files (`/etc/pve/nodes/<node>/host.fw`) are written before `cluster.fw`, so any node listed in `pve_firewall_disabled_nodes` stays disabled when the datacenter firewall is enabled.
- Datacenter firewall (`/etc/pve/firewall/cluster.fw`): drops inbound traffic by default and allows outbound. Corosync and migration between nodes are allowed by PVE's built-in rules for the cluster network.
  - `management` ipset (`pve_firewall_management`): admin LAN, tailnet, and the PVE nodes. PVE generates GUI/API, SSH, SPICE, and VNC console rules from this ipset automatically.
  - `ceph_clients` ipset (`pve_firewall_ceph_clients`): the PVE nodes and the `k8s` nodes.
  - Cluster rules (`templates/cluster.fw.j2`): Ceph from `+dc/ceph_clients`, Tailscale direct connections, and Ping from `+dc/management`.
- Guest firewalls (`/etc/pve/firewall/<vmid>.fw`, `pve_firewall_guests`): currently CT 116 (`kether`); see [arcane](../../../terraform/environments/arcane/README.md#access-and-firewall) for its rules.

## Templates and snippets

### Talos VM template

`task pve:talos-template` creates VM 9001 (`talos-template`) on the shared block storage `ceph-rbd` from the Image Factory nocloud image, via root SSH to `hod` (`HOST` defaults to `root@192.168.20.10`). It is a no-op when VM 9001 already exists.

- Default `TALOS_VERSION` and `SCHEMATIC` live in `ansible/environments/pve/Taskfile.yml` (keep in sync with `talos_version` and `schematic_id` in `terraform/environments/k8s/k8s.auto.tfvars` and `k8s-test.auto.tfvars`).
- To move to a new Talos version or schematic for new clones: delete VM 9001, run `task pve:talos-template TALOS_VERSION=<ver> SCHEMATIC=<id>` (or update the defaults in `Taskfile.yml`), and update the cluster `.auto.tfvars`. Running cluster nodes are upgraded with `talosctl upgrade` instead (see [the k8s README](../../../terraform/environments/k8s/README.md#module-versions-and-upgrades)).
- Why `ceph-rbd` rather than `strix0`: the Telmate Proxmox provider reuses a file storage's volume name (`<vmid>/<file>.raw`) when cloning to `local-lvm` and fails, whereas an RBD volume works.

### LXC templates

`task pve:lxc-templates` downloads the Debian 13 and NixOS LXC templates to `/mnt/pve/strix0/template/cache` via root SSH to `hod` (no-op for files that already exist). Template filenames and the pinned NixOS Hydra build URL and SHA-256 live in `ansible/environments/pve/Taskfile.yml`; the NixOS download is verified by SHA-256 before moving into place.

### Cloud-init snippets

`task pve:snippet HOST=user@hod` uploads `ansible/cloudinit-snippets/password-auth.yml` (override with `SRC=` / `DEST=`) to `/mnt/pve/strix0/snippets/password-auth.yml`. `strix0` is shared NFS storage with the `snippets` content type enabled, so one upload serves every node.

To attach the snippet as cloud-init vendor-data for a Terraform environment, set in `terraform/environments/<env>/*.auto.tfvars`:

```hcl
cloudinit_vendor_snippet = "strix0:snippets/password-auth.yml"
```

Do not attach it as `user=`: that replaces the Proxmox-generated user-data and drops the Terraform-managed user, password, and SSH key.

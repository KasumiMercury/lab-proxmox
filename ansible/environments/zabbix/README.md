# zabbix

Zabbix with TimescaleDB on `strix`, monitoring network devices over SNMP and the Linux side of the Proxmox nodes via active Zabbix agent 2 checks.

## Commands

Run from the repository root (or without the `zabbix:` prefix from this directory; alias `zbx`):

```bash
task zabbix:setup                        # alias: task zbx:setup
```

Runs `ansible/playbooks/setup-zabbix.yml` against the static inventory `ansible/inventory/hosts.yml` (roles `zabbix_server` on `strix`, `zabbix_agent` on the `pve` group). Prompts for `strix`'s sudo password (`--ask-become-pass`). Pass extra `ansible-playbook` flags after `--`.

## Required secrets

Stored in `ansible/inventory/host_vars/strix/secrets.sops.yaml` (see [the root README](../../../README.md#secrets)):

- `vault_zabbix_db_password`: PostgreSQL password for the `zabbix` role/database.
- `vault_zabbix_admin_password`: set on `Admin` through the Zabbix API on the first run (when `Admin` / `zabbix` still works).
- `vault_zabbix_snmp_community`: stored as the global secret macro `{$SNMP_COMMUNITY}`.
- `vault_tailscale_oauth_client_secret`: same OAuth client (`tag:strix`) as [monitoring](../monitoring/README.md).
- `vault_slack_bot_token`: bot token of the Slack App shared with Grafana (scopes `chat:write`, `im:write`, `groups:write`, `reactions:write`, bot invited to `#zabbix`).

## strix (`zabbix_server` role)

Docker Compose project in `/srv/zabbix` (`ansible/roles/zabbix_server/`):

- **Stack**: TimescaleDB (PostgreSQL 17), Zabbix server (trapper port published on `192.168.110.5:10051`), frontend (`nginx`, `127.0.0.1:8080`), agent 2, and a Tailscale container publishing the frontend as `https://zabbix.<tailnet>.ts.net`.
- **Built-in host**: `"Zabbix server"` is pointed at the `zabbix-agent` container; it sees the container's filesystems and interfaces, not `strix`'s.

### Database and TimescaleDB

- Zabbix server creates the schema on its first start and, with `ENABLE_TIMESCALEDB=true`, turns history and trends into hypertables.
- `timescaledb-tune` sizes PostgreSQL for `timescaledb_tune_memory` (`1GB`) when the database is initialized.
- `max_connections` is overridden on the command line (`timescaledb_max_connections`, `100`): `timescaledb-tune` caps it at `25` for that memory size, while the Zabbix server alone needs about `30`.
- On each run, the role executes `ALTER EXTENSION timescaledb UPDATE` and restarts `zabbix-server` if the extension changed.
- A database created by Zabbix 7.4 does not get a `history_json` hypertable from the 8.0 upgrade; the role then stops `zabbix-server` and runs the image's `timescaledb.sql`.

### Slack notifications

Managed through the Zabbix API (`tasks/slack.yml`, settings in `defaults/main.yml`):

- Sets `{$ZABBIX.URL}` so notification messages link back to the frontend.
- Enables the built-in `"Slack"` media type with `vault_slack_bot_token` in alarm mode (updates the Slack message on resolution and acknowledgement) and attaches `#zabbix` to `Admin`.
- Maintains the `"Notify Slack"` action for problems at or above `Average` (severity `3`) or whose name contains `Temperature` (catching Warning temperature triggers), skipping suppressed/maintenance problems.

## Network devices (SNMP)

Configured via `zabbix_snmp_hosts` in `ansible/roles/zabbix_server/defaults/main.yml` (SNMPv2c, host group `"Network devices"`). The role creates missing hosts and keeps their SNMP interface, group, linked templates, and listed host macros in line; anything else set in the UI is kept.

- **Cisco 891FJ** (`192.168.110.1`, template `"Cisco IOS by SNMP"`):
  - No temperature sensor values (`ciscoEnvMonPresent = cAccessMon`; `CISCO-ENVMON-MIB` temperature rows have empty descriptions and value `0`, entity sensor MIBs are empty, `show environment` only says `"normal"`).
  - `"Cisco IOS by SNMP"` still discovers the rows and watches their state (warning/critical triggers); the host macro `{$TEMP_CRIT_LOW} = -273` silences its `"Temperature is too low"` trigger for the `0 °C` values.
- **AT-x210-16GT** (`192.168.10.2`, templates `"Network Generic Device by SNMP"` and `"Allied Telesis AlliedWare Plus environment by SNMP"`):
  - Reached across the 891FJ's zone-based firewall (`Vlan100` = zone `SERVER`, `Vlan10` = `MANAGEMENT`): only the zone-pair `SERVER-to-MANAGEMENT` (ACL `ACL-SERVER-TO-MGMT-MONITOR`: SNMP and ping from `192.168.110.5` to `192.168.10.2`) lets `strix` reach the switch; the router itself is in the `self` zone and answers directly.
- **Own templates** (`ansible/roles/zabbix_server/files/templates/`, `zabbix_own_templates`): imported through the API only when `configuration.importcompare` reports a difference; templates in `zabbix_removed_templates` are deleted along with what they created on the hosts.
  - `"Allied Telesis AlliedWare Plus environment by SNMP"` reads `AT-ENVMONv2-MIB`: temperature (value, upper threshold, status) and voltages (value, status). High on out-of-range status; Warning within `{$AT.TEMP.WARN.MARGIN}` (`10 °C`) of the upper threshold.

### Manual SNMP setup on the devices

Configure SNMP by hand, read-only and restricted to `strix`, using the community from the sops file:

```bash
sops decrypt --extract '["vault_zabbix_snmp_community"]' ansible/inventory/host_vars/strix/secrets.sops.yaml
```

- **Cisco IOS**:
  ```text
  access-list 99 permit 192.168.110.5
  snmp-server community <community> RO 99
  ```
- **AlliedWare Plus**:
  ```text
  snmp-server
  snmp-server community <community> ro <access-list>
  ```
  using a standard access list that permits only `192.168.110.5`.

## Proxmox nodes (`zabbix_agent` role)

Second play of `ansible/playbooks/setup-zabbix.yml` (`ansible/roles/zabbix_agent/`):

- Installs Zabbix agent 2 from the official Zabbix apt repository (`zabbix_agent_series` in `ansible/roles/zabbix_agent/defaults/main.yml`; keep it in step with `zabbix_version` in `zabbix_server`) and `lm-sensors`.
- **Active checks only**: the router lets `192.168.20.0/24` reach `strix` (`192.168.110.5:10051`) but not the reverse. No encryption between agent and server for now.
- **Host registration**: `zabbix_server` registers every host in the `pve` inventory group in `"Hypervisors"` without interfaces, linked to `"Linux by Zabbix agent active"` (the Proxmox and Ceph metrics stay in [monitoring](../monitoring/README.md)) and `"Linux lm-sensors by Zabbix agent active"`. `{$NET.IF.IFNAME.NOT_MATCHES}` also drops the Proxmox guest and firewall interfaces (`tap`, `fwbr`, `fwpr`, `fwln`).
- **`lm-sensors` template**: user parameter `lmsensors.json` returns `sensors -j` (stderr dropped). Discovery keeps every `temp*_input` above `-273 °C` and takes the chip's `_max` / `_crit` as thresholds when they are within `0`–`200 °C` (NVMe sub-sensors report `65261 °C`). High above crit; Warning above max, or above `{$LMSENSORS.TEMP.WARN}` (`80 °C`, context `<chip>/<sensor>`) for sensors without a max.

## Versions and upgrade caveats

Versions (`timescaledb_version`, `zabbix_version`, `zabbix_tailscale_version`) live in `ansible/roles/zabbix_server/defaults/main.yml` and `zabbix_agent_series` in `ansible/roles/zabbix_agent/defaults/main.yml` (see [ansible/README.md](../../README.md#versions)).

- **A new Zabbix major upgrades the database on start and cannot be rolled back.** Copy the data directory on `strix` first, with the stack stopped; to go back, restore the copy and the previous `zabbix_version`:
  ```bash
  cd /srv/zabbix && sudo docker compose stop && sudo cp -a data/postgres data/postgres.bak
  ```
  The new server refuses to upgrade for about a minute while the old one still counts as running, and Docker restarts it until then.
- Changing `zabbix_agent_series` also upgrades the installed agent package.
- Zabbix Docker tags are `ubuntu-x.y.z` (regex versioning in `renovate.json`).
- **TimescaleDB updates require manual approval** on the Renovate Dependency Dashboard: Zabbix only supports the TimescaleDB versions listed in its installation requirements, and the PostgreSQL major in the tag (`-pg17`) **cannot** be changed in place.

# Ansible

Ansible configures the Debian LXC containers, the Ubuntu test VM, the Proxmox nodes, and the NAS (`strix`). Roles live in `roles/` (`roles_path` in `ansible.cfg`).

Talos clusters (`k8s`, `k8s-test`) are not managed by Ansible; see [terraform/environments/k8s/README.md](../terraform/environments/k8s/README.md). NixOS containers (`samba`, `nextcloud`) use `<env>:rebuild` rather than Ansible (`<env>:ans:inventory` is only used to look up the container's IP).

## Environments

- Terraform-backed (generated inventory):
  - [immich](../terraform/environments/immich/README.md) (`playbooks/setup-immich.yml`)
  - [arcane](../terraform/environments/arcane/README.md) (`playbooks/setup-arcane.yml`)
  - [test](../terraform/environments/test/README.md) (`playbooks/setup.yml`)
- Static inventory (`inventory/hosts.yml`, groups `pve` and `nas` — hosts not created by Terraform):
  - [pve](environments/pve/README.md) (`playbooks/setup-pve.yml`, `playbooks/setup-pve-firewall.yml`)
  - [monitoring](environments/monitoring/README.md) (`playbooks/setup-monitoring.yml`)
  - [zabbix](environments/zabbix/README.md) (`playbooks/setup-zabbix.yml`)

## Inventory

- Generate for a Terraform environment: `task <env>:ans:inventory` -> `inventory/<env>.ini`.
- `scripts/generate_inventory.sh` writes `[<env>]` with every VM or container. Hosts with a non-empty Terraform `role` are also listed in `[<env>_<role>]` (hyphens become underscores), e.g. `arcane_manager` or `test_<role>`.
- Static hosts (`hod`, `yesod`, `netzach` in `pve`; `strix` in `nas`) are defined in `inventory/hosts.yml`.

## Playbooks

- `playbooks/setup.yml`: waits for SSH, gathers facts, then applies role `baseline` (Japanese locale `ja_JP.UTF-8`, timezone `Asia/Tokyo`, Japanese keyboard layout, `bashtop`).
- `taskfiles/ansible.yml` defaults `ANSIBLE_PLAYBOOK` to `playbooks/setup.yml`. Environments with a service playbook (`immich`, `arcane`) set `ANSIBLE_PLAYBOOK` in their own `Taskfile.yml`.
- Override the playbook on any run with `ANSIBLE_PLAYBOOK=...`, and pass extra `ansible-playbook` flags after `--` (for example, `task arcane:ans:run -- --limit binah --check --diff`).

## SSH auth

Key-based authentication is the default, with `ssh:agent` loading the SSH key automatically (see [the root README](../README.md#ssh-agent)).

- `ANSIBLE_USE_PASSWORDS`: `true` or `false` (default `false`) to include or exclude passwords when generating `inventory/<env>.ini`.
- `ANSIBLE_REMOTE_USER`: overrides the SSH user for `<env>:ans:run` and `<env>:ans:ping`.
- `ANSIBLE_PRIVATE_KEY_FILE`: overrides the private key path, e.g. `ANSIBLE_PRIVATE_KEY_FILE=~/.ssh/id_ed25519 task test:ans:ping`.
- `ANSIBLE_SSH_ARGS`: disable host key checking when needed:
  ```bash
  export ANSIBLE_SSH_ARGS='-o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no'
  ```

## Secrets

- `inventory/{host,group}_vars/**/*.sops.yaml` are encrypted with sops and decrypted on inventory load by the `community.sops.sops` vars plugin enabled in `ansible.cfg` (see [the root README](../README.md#secrets)).
- Generate per-host secrets (`ansible_password` and `ansible_become_password`) from Terraform outputs:
  ```bash
  task <env>:ans:hostvars-secrets   # -> inventory/host_vars/<vm>/secrets.sops.yaml
  ```
- Generate an inventory without inline passwords afterwards:
  ```bash
  ANSIBLE_USE_PASSWORDS=false task <env>:ans:inventory
  ```

## Versions

- Every pinned version a role installs is a variable in `roles/<role>/defaults/main.yml` with a `# renovate: datasource=... depName=... [registryUrl=...]` comment on the line above. The same comment format works in `kubernetes/*.yaml` (e.g. `argocd.yaml`).
- Renovate (custom regex managers in `../renovate.json`) opens bump PRs, and rerunning the playbook applies them.
- Covered: Docker images, release binaries (`vmagent`), PyPI packages (`prometheus-pve-exporter`), Grafana plugins and dashboards (tracked through custom datasources for the grafana.com API), and packages from vendor apt repositories pinned as `pkg=<version>` (Tailscale on the containers, `datasource=deb`).
- Not pinned: distribution packages (security updates), Tailscale on `hod` (updates itself), and major series that require their own migration (`zabbix_agent_series`).

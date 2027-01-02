# lab-proxmox

Infrastructure as Code for the Proxmox homelab (`hod`, `yesod`, `netzach`, and the NAS `strix`), managed with Terraform, Ansible, NixOS, and Task.

## Environments

| Environment | What it runs | Where | Docs |
| --- | --- | --- | --- |
| `k8s` | Talos Linux Kubernetes cluster (control plane + 2 workers) | `hod`, `netzach`, `yesod` | [terraform/environments/k8s/README.md](terraform/environments/k8s/README.md) |
| `k8s-test` | Single-node Talos cluster for trying changes | `yesod` | [terraform/environments/k8s-test/README.md](terraform/environments/k8s-test/README.md) |
| `samba` | Samba file server (NixOS LXC `gnosis`) | `yesod` | [terraform/environments/samba/README.md](terraform/environments/samba/README.md) |
| `nextcloud` | Nextcloud (NixOS LXC `athanor`) | `yesod` | [terraform/environments/nextcloud/README.md](terraform/environments/nextcloud/README.md) |
| `immich` | Immich photo/video server (Debian LXC `chokmah`) | `yesod` | [terraform/environments/immich/README.md](terraform/environments/immich/README.md) |
| `arcane` | Arcane Docker manager (`kether`) and agents (`binah`, `chesed`) | `hod`, `yesod`, `netzach` | [terraform/environments/arcane/README.md](terraform/environments/arcane/README.md) |
| `test` | Ubuntu cloud-init test VM (`test-vm`) | `hod` | [terraform/environments/test/README.md](terraform/environments/test/README.md) |
| `pve` | Proxmox node tuning, firewall, VM/LXC templates, snippets | `hod`, `yesod`, `netzach` | [ansible/environments/pve/README.md](ansible/environments/pve/README.md) |
| `monitoring` (`mon`) | VictoriaMetrics, VictoriaLogs, Grafana; node metrics and journals | `strix`, `hod`, `yesod`, `netzach` | [ansible/environments/monitoring/README.md](ansible/environments/monitoring/README.md) |
| `zabbix` (`zbx`) | Zabbix + TimescaleDB; SNMP network devices and PVE active agents | `strix`, `hod`, `yesod`, `netzach` | [ansible/environments/zabbix/README.md](ansible/environments/zabbix/README.md) |

## Repository layout

- `Taskfile.yml` — top-level Task entrypoint including each environment's Taskfile
- `taskfiles/` — reusable Taskfile templates (`terraform.yml`, `ansible.yml`, `nixos.yml`, `talos.yml`, `ssh.yml`)
- `terraform/shared/` — backend, providers, root module, and variables shared by VM/LXC environments
- `terraform/modules/` — `proxmox_cloudinit`, `proxmox_lxc`, `talos_cluster`
- `terraform/environments/<env>/` — per-environment Terraform root, tfvars, encrypted credentials, `Taskfile.yml`, `README.md`
- `ansible/` — playbooks, roles, static and generated inventories, cloud-init snippets, and `environments/<env>/` (see [ansible/README.md](ansible/README.md))
- `nixos/` — NixOS flake for the LXC containers (`gnosis`, `athanor`)
- `kubernetes/` — Talos cluster bootstrap script and manifests (`bootstrap.sh`, `argocd.yaml`, `coredns-spread.yaml`)
- `cilium/` — git submodule of [lab-cilium](https://github.com/KasumiMercury/lab-cilium) shared with `lab-argo` (`git submodule update --init`)
- `mise.toml`, `.sops.yaml`, `renovate.json`, `lefthook.yml` — tool pins, sops recipients, Renovate rules, pre-push hooks

## Prerequisites and environment variables

Install the required tools (`terraform`, `task`, `ansible`, `sops`, `age`, `jq`, `kubectl`, `talosctl`, `helm`, `yq`, etc.) via `mise.toml`. `.envrc` loads `.env` automatically (see `.env.example`):

- `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY`: S3 backend credentials
- `AWS_ENDPOINT_URL_S3`: S3-compatible endpoint (Cloudflare R2: `https://<account_id>.r2.cloudflarestorage.com`)
- `PM_API_URL`: Proxmox API endpoint, e.g. `https://pve.example:8006/api2/json`
- `PM_API_TOKEN_ID` / `PM_API_TOKEN_SECRET`: Proxmox API token pair (or use `PM_USER` / `PM_PASS`)
- `SSH_KEY_FILE`: SSH private key loaded by `ssh:agent` (default `~/.ssh/id_ed25519`)
- `ANSIBLE_PRIVATE_KEY_FILE`, `ANSIBLE_REMOTE_USER`: override defaults when running Ansible tasks (see [ansible/README.md](ansible/README.md#ssh-auth))

## Workflow and task naming

Each environment is a Task namespace (`task <env>:<action>`). `ans:` marks the tasks that run Ansible or prepare its inventory and secrets. Run `task --list` to see every available task. An environment's tasks also run without the namespace prefix from inside its directory (for example, `cd terraform/environments/immich && task plan`).

Short namespace aliases: `mon` for `monitoring`, `zbx` for `zabbix`. Task alias: `ssh:key` for `ssh:agent`.

Typical lifecycle for a Terraform + Ansible environment (such as `test`):

1. `task test:plan`
2. `task test:apply`
3. `task test:ans:inventory`
4. `task test:ans:ping`
5. `task test:ans:run`
6. `task test:destroy`

`task test:deploy` runs `apply` and `ans:run` (which depends on `ans:inventory` and `ssh:agent`) in one go. Every Terraform-backed task depends on `<env>:init`, which runs once per invocation.

Which tasks an environment exposes depends on how it is managed:

- All Terraform environments: `init`, `plan`, `apply`, `destroy`, `output`
- Non-Talos Terraform environments (`samba`, `nextcloud`, `immich`, `arcane`, `test`): `passwords`, `ans:inventory`
- Ansible-managed Terraform environments (`immich`, `arcane`, `test`): `ans:ping`, `ans:run`, `deploy`, `ans:hostvars-secrets`
- NixOS environments (`samba`, `nextcloud`): `rebuild`
- Talos environments (`k8s`, `k8s-test`): `config`, `hod-config`, `tunnel`, `bootstrap`, `argocd-password`, `argocd-ui`
- Static Ansible environments (`pve`, `monitoring`, `zabbix`): `setup` (plus `firewall`, `snippet`, `talos-template`, `lxc-templates` under `pve`)

## SSH agent

Tasks that connect over SSH (`<env>:ans:ping`, `<env>:ans:run`, `<env>:deploy`, `<env>:rebuild`, `pve:setup`, `pve:firewall`, `monitoring:setup`, `zabbix:setup`) depend on `ssh:agent` (alias `ssh:key`), which ensures the SSH key is loaded in an `ssh-agent`:

- If the shell already has an agent (`SSH_AUTH_SOCK`), the key is added there. Otherwise an agent is started on a fixed socket (`~/.ssh/lab-proxmox-agent.sock`) shared by all tasks, so the passphrase is asked once per boot, not per task.
- Key path: `SSH_KEY_FILE`, falling back to `ANSIBLE_PRIVATE_KEY_FILE`, then `~/.ssh/id_ed25519`. Put the matching `.pub` next to it, or the task derives it once.
- `task ssh:agent-stop` stops the fixed-socket agent only.
- Skipped automatically when `ANSIBLE_USE_PASSWORDS=true`.

## Terraform layout

- `terraform/shared/`: backend, providers, root module (`main.tf`), and variables shared by every VM/LXC environment.
- `terraform/environments/<env>/`: symlinks to `../../shared/*.tf`, plus `<env>.auto.tfvars`, `<env>_credential.sops.json`, `Taskfile.yml`, `README.md`, and `.terraform.lock.hcl`. `k8s` has its own root module for Talos (`terraform/modules/talos_cluster`), and `k8s-test` symlinks `backend.tf`, `main.tf`, and `variable.tf` to `../k8s/` (and `providers.tf` to `../../shared/providers.tf`).
- VMs get the Proxmox tags `<env>` (directory name), their `role` (if set), and `terraform`.
- State key is set at init: `terraform init -backend-config="key=proxmox/<env>/terraform.tfstate"` (`<env>:init` handles this).
- Backend is Cloudflare R2 (S3-compatible); endpoint and credentials come from `AWS_*` environment variables.

### Cloud-init

- Proxmox generates cloud-init user-data from Terraform (`ciuser` / `cipassword` / `sshkeys`).
- On Ubuntu cloud images, that user gets passwordless sudo and key-only SSH by default, so no snippet is needed for the default (key-based) Ansible flow.
- To allow SSH password auth (needed for `ANSIBLE_USE_PASSWORDS=true`), upload and attach `password-auth.yml` as vendor-data; see [cloud-init snippets](ansible/environments/pve/README.md#cloud-init-snippets).

### Adding an environment

1. Create `terraform/environments/<env>/` and symlink the four `../../shared/*.tf` files (or `../k8s/` for a Talos cluster). On Windows, enable `git config core.symlinks true` before checkout.
2. Add `<env>.auto.tfvars` and (if using VMs or containers) `<env>_credential.sops.json`.
3. Add a `Taskfile.yml` that flattens the matching template from `taskfiles/` (`ansible.yml`, `nixos.yml`, `talos.yml`, or `terraform.yml`).
4. Add an include for `<env>` in the top-level `Taskfile.yml`.
5. Add `terraform/environments/<env>/README.md` and list the environment in the table above.

## NixOS and Debian containers

Containers are unprivileged LXCs managed by `terraform/modules/proxmox_lxc`, running either NixOS (`gnosis`, `athanor`) or Debian 13 (`chokmah`, `kether`, `binah`, `chesed`). `task pve:lxc-templates` downloads both templates to `strix0` (see [LXC templates](ansible/environments/pve/README.md#lxc-templates)).

- Declaration and credentials: containers are declared in `containers` (`<env>.auto.tfvars`) with credentials in `credentials_ct` (`<env>_credential.sops.json`). They log in over SSH as `root` with the keys in `ssh_key`.
- Creation-only fields: `ostemplate`, `password`, and `ssh_public_keys` are only applied at creation; later changes are ignored (`ignore_changes`).
- Backups: mount points are excluded from `vzdump` backups unless `backup = true` is set in `mountpoints`.
- Debian containers (`immich`, `arcane`): configured with `task <env>:ans:run` or `task <env>:deploy` (see [ansible/README.md](ansible/README.md)).

### NixOS containers

```bash
task <env>:rebuild                           # build and activate (ACTION=switch by default)
ACTION=test task <env>:rebuild               # activate without making it the boot default (also: boot, dry-activate)
task <env>:rebuild -- --rollback             # roll back one generation
```

- Configuration lives in the `nixos/` flake (`samba:rebuild`, `nextcloud:rebuild`). The flake is evaluated on this machine and built in the container (`--build-host`), so an arm64 Mac needs no Linux builder.
- You can also roll back inside the container with `nixos-rebuild switch --rollback --no-reexec`. Rollback reverts the system only, not data.
- Do not run Ansible against NixOS containers: the `baseline` role uses `apt` and fails there (`ans:run` and `deploy` are excluded on NixOS environments).

### Destroying a container

Destroying a container deletes every volume it owns, mount point data included. To prevent accidental data loss, `terraform/modules/proxmox_lxc` sets `prevent_destroy = true` (so `task <env>:destroy` fails) and defaults the Proxmox `protection` flag to `true`. Remove both on purpose before tearing a container down; removing one cleanly takes:

1. Disable the Proxmox protection flag (in Proxmox or via `protection = false`).
2. `terraform state rm 'module.proxmox_lxc["<key>"]'` inside `terraform/environments/<env>/`.
3. `pct destroy <vmid>` on its Proxmox node.
4. Remove the container's entries from `<env>.auto.tfvars` and `<env>_credential.sops.json`.

## Secrets

- Every secret is a `*.sops.*` file encrypted with [sops](https://github.com/getsops/sops) to the age keys in `.sops.yaml`: the primary key in `~/.config/sops/age/keys.txt` (sops' default location) and a backup key kept offline and in Vaultwarden.
- Edit in place:
  ```bash
  sops terraform/environments/<env>/<env>_credential.sops.json
  sops ansible/inventory/host_vars/strix/secrets.sops.yaml
  ```
- Terraform: `<env>:plan`, `<env>:apply`, and `<env>:destroy` decrypt `<env>_credential.sops.json` into a FIFO (`sops exec-file`) and pass it as `-var-file`, so no plaintext is written to disk. Environments without one (`k8s`, `k8s-test`) run plain `terraform`.
- Ansible: the `community.sops.sops` vars plugin (`ansible/ansible.cfg`) decrypts `ansible/inventory/{host,group}_vars/**/*.sops.yaml` when the inventory loads (`sops` must be on `PATH`; `mise` installs it). See [ansible/README.md](ansible/README.md#secrets) for per-host secret generation (`<env>:ans:hostvars-secrets`).
- After adding or removing a key in `.sops.yaml`, re-encrypt all secret files with:
  ```bash
  task secrets:updatekeys
  ```

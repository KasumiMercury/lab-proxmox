# nextcloud

Nextcloud running in an unprivileged NixOS LXC (`athanor`) on `yesod`.

## Commands

Run from the repository root (or without the `nextcloud:` prefix from this directory). Common Terraform tasks (`plan`, `apply`, `output`, `passwords`, `ans:inventory`) follow [workflow and task naming](../../../README.md#workflow-and-task-naming):

```bash
task nextcloud:rebuild                   # build and activate NixOS on athanor (ACTION=test to test without boot default)
task nextcloud:rebuild -- --rollback     # roll back one NixOS generation (does not undo database upgrades)
```

Do not run Ansible against this container (NixOS; `ans:run` and `deploy` are excluded). For shared LXC rules and NixOS rebuild details, see [NixOS and Debian containers](../../../README.md#nixos-and-debian-containers).

**Destroying this container**: `task nextcloud:destroy` fails while `prevent_destroy` is set (and the Proxmox `protection` flag blocks removal on the node). Destroying the container deletes `mp0` and all Nextcloud data; see [destroying a container](../../../README.md#destroying-a-container) for the removal procedure.

## Setup

1. Download the LXC templates once (see [LXC templates](../../../ansible/environments/pve/README.md#lxc-templates)):
   ```bash
   task pve:lxc-templates
   ```
2. Create the container with Terraform:
   ```bash
   task nextcloud:plan
   task nextcloud:apply
   ```
3. Build and activate NixOS (sets up Nextcloud, nginx, PHP-FPM, PostgreSQL, Redis, and `tailscaled`):
   ```bash
   task nextcloud:rebuild
   ```
4. Inside `athanor`, join Tailscale and configure `tailscale serve` to expose `http://127.0.0.1:80` as `https://athanor.<tailnet>.ts.net`. The serve settings and node identity live in `/var/lib/tailscale`, not in the flake.

## Container, access, and storage

Defined in `nextcloud.auto.tfvars`, `nixos/modules/nextcloud.nix`, `nixos/hosts/athanor.nix`, and `nixos/modules/lxc.nix`:

- Container: `athanor` (VMID 112) on `yesod`, 2 vCPUs, 2048 MB RAM, 512 MB swap, 16 GB rootfs (`local-lvm`), `vmbr0` (VLAN 100).
- Stack: Nextcloud with nginx, PHP-FPM, PostgreSQL, and Redis (Redis is enabled by the NixOS `services.nextcloud` module default; `package` and PostgreSQL major are pinned in `nixos/modules/nextcloud.nix`).
- Access: reached only through `tailscale serve` as `https://athanor.<tailnet>.ts.net`; nginx listens on `127.0.0.1:80` only. Tailscale runs with `userspace-networking`.
- Storage: `config/` and `data/` live in `/mnt/monad/nextcloud` on `mp0` (500 GB on `monad`, `yesod`'s local HDD, so the container stays on `yesod`), bind-mounted to `/var/www/html` because the database refers to that path. The Nextcloud application code comes from the Nix store, and PostgreSQL lives on the root disk (`local-lvm`).

## Upgrading Nextcloud

**Take a Proxmox snapshot on `yesod` before every upgrade**:

```bash
pct snapshot 112 <name>
```

Rolling back a NixOS generation does **not** undo a Nextcloud database upgrade.

- **Minor and patch updates**: `nixos/flake.lock` is shared with [samba](../samba/README.md). After merging the Renovate PR for `nixos/flake.lock` (or running `nix flake update` in `nixos/`), take the snapshot above, then rebuild both containers:
  ```bash
  task nextcloud:rebuild
  task samba:rebuild
  ```
  `nextcloud:rebuild` runs `occ upgrade` automatically.
- **Major updates**: bump `services.nextcloud.package` in `nixos/modules/nextcloud.nix` one major version at a time. Renovate offers a new major on the Dependency Dashboard, and `nixpkgs` must have the package first.

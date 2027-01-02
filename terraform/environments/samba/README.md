# samba

Samba file server running in an unprivileged NixOS LXC (`gnosis`) on `yesod`.

## Commands

Run from the repository root (or without the `samba:` prefix from this directory). Common Terraform tasks (`plan`, `apply`, `output`, `passwords`, `ans:inventory`) follow [workflow and task naming](../../../README.md#workflow-and-task-naming):

```bash
task samba:rebuild                       # build and activate NixOS on gnosis (ACTION=test to test without boot default)
task samba:rebuild -- --rollback         # roll back one NixOS generation (system only, not data)
```

Do not run Ansible against this container (NixOS; `ans:run` and `deploy` are excluded). For shared LXC rules and NixOS rebuild details, see [NixOS and Debian containers](../../../README.md#nixos-and-debian-containers).

**Destroying this container**: `task samba:destroy` fails while `prevent_destroy` is set (and the Proxmox `protection` flag blocks removal on the node). Destroying the container deletes `mp0` and all share data; see [destroying a container](../../../README.md#destroying-a-container) for the removal procedure.

## Setup

1. Download the LXC templates once (see [LXC templates](../../../ansible/environments/pve/README.md#lxc-templates)):
   ```bash
   task pve:lxc-templates
   ```
2. Create the container with Terraform:
   ```bash
   task samba:plan
   task samba:apply
   ```
3. Build and activate NixOS (sets up Samba and `samba-wsdd`):
   ```bash
   task samba:rebuild
   ```
4. Samba passwords and the machine SID are not in the flake: they live in `passdb.tdb` and `secrets.tdb` in `/var/lib/samba/private`. When replacing an existing container, stop Samba, copy both files from the old container while keeping the same hostname (`gnosis`, because the SID is stored under it), and start Samba again.

## Container and share

Defined in `samba.auto.tfvars`, `nixos/modules/samba.nix`, `nixos/hosts/gnosis.nix`, and `nixos/modules/lxc.nix`:

- Container: `gnosis` (VMID 111) on `yesod`, 2 vCPUs, 1024 MB RAM, 512 MB swap, 16 GB rootfs (`local-lvm`), `vmbr0` (VLAN 100).
- Share `[shared]`: `/mnt/monad`, an 800 GB storage-backed mount point (`mp0`) on `monad` (`yesod`'s local HDD), so the container cannot move to another node.
- Files are written as `mercury` (UID/GID 1000). `samba-wsdd` is enabled for Windows discovery.

## Upgrading

`nixos/flake.lock` is shared with [nextcloud](../nextcloud/README.md#upgrading-nextcloud): updating it affects both containers, so snapshot Nextcloud before rebuilding both `nextcloud` and `samba`.

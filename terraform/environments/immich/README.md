# immich

Immich photo and video server running with Docker Compose in an unprivileged Debian 13 LXC (`chokmah`) on `yesod`.

## Commands

Run from the repository root (or without the `immich:` prefix from this directory). Common Terraform and Ansible tasks (`plan`, `apply`, `ans:inventory`, `ans:ping`, `ans:hostvars-secrets`, `output`, `passwords`) follow [workflow and task naming](../../../README.md#workflow-and-task-naming):

```bash
task immich:deploy                       # immich:apply, then immich:ans:run
task immich:ans:run                      # runs ansible/playbooks/setup-immich.yml
task immich:ans:run -- --ssh-common-args='-o ProxyJump=root@hod'   # off the LAN
```

**Destroying this container**: `task immich:destroy` fails while `prevent_destroy` is set (and the Proxmox `protection` flag blocks removal on the node). Destroying the container deletes `mp0` and all uploaded media; see [destroying a container](../../../README.md#destroying-a-container) for the removal procedure.

## Setup

1. Download the LXC templates once (see [LXC templates](../../../ansible/environments/pve/README.md#lxc-templates)):
   ```bash
   task pve:lxc-templates
   ```
2. Create CT 115 with Terraform:
   ```bash
   task immich:plan
   task immich:apply
   ```
3. Pass `/dev/dri/renderD128` into CT 115 for VAAPI transcoding (reboots CT 115 when added; see [iGPU render node passthrough](../../../ansible/environments/pve/README.md#igpu-render-node-passthrough)):
   ```bash
   task pve:setup
   ```
4. Configure and start Immich (runs `ansible/playbooks/setup-immich.yml`):
   ```bash
   task immich:ans:run
   ```
   Once CT 115 already has the render node, `task immich:deploy` runs `apply` and `ans:run` together.
5. Log in to Tailscale inside `chokmah`, then rerun `task immich:ans:run` so the role configures `tailscale serve`:
   ```bash
   tailscale up --advertise-tags=tag:container
   ```

## How it works

Defined in `immich.auto.tfvars`, `ansible/playbooks/setup-immich.yml`, and `ansible/roles/immich/`:

- Container: `chokmah` (VMID 115) on `yesod`, 4 vCPUs, 4096 MB RAM, 1024 MB swap, 32 GB rootfs (`local-lvm`), `vmbr0` (VLAN 100).
- Storage: photos and videos (`UPLOAD_LOCATION`) live on `/mnt/monad/immich`, a 500 GB mount point (`mp0`) on `monad`, so the container stays on `yesod`. PostgreSQL (`/var/lib/immich/postgres`) and Docker images stay on the rootfs (`local-lvm`).
- Compose and versions: runs in `/opt/immich`. `docker-compose.yml` and `hwaccel.transcoding.yml` are downloaded from the GitHub release pinned by `immich_version` in `ansible/roles/immich/defaults/main.yml` (which also pins `immich_tailscale_version`). `docker-compose.override.yml` restricts the server to `127.0.0.1:2283` and extends the VAAPI transcoding config.
- Hardware transcoding: `task pve:setup` passes `/dev/dri/renderD128` into CT 115 (`pve_lxc_render_node` on `yesod`). The `immich` role writes the VAAPI settings (`immich_ffmpeg_accel`) into Immich's PostgreSQL `system_metadata` table and restarts `immich_server` on change.
- Database password: generated once into `/opt/immich/db_password` on the container.
- Access: the server listens on `127.0.0.1:2283` only and is published to the tailnet (not the internet) by `tailscale serve` as `https://chokmah.<tailnet>.ts.net` (`tailscaled` runs with `--tun=userspace-networking`).

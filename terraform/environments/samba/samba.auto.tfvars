nameserver = "192.168.0.1"

# Samba file server migrated from the former gnosis VM (now deleted).
# The share lives on the mp0 volume on monad (yesod's local HDD), so the container stays on yesod.
containers = {
  "gnosis" = {
    target_node = "yesod"
    vmid        = 111
    hostname    = "gnosis"
    ostemplate  = "strix0:vztmpl/nixos-26.11-358009297-lxc-proxmox_amd64.tar.xz"
    cores       = 2
    memory      = 1024
    swap        = 512
    rootfs_size = 16
    mountpoints = [
      { storage = "monad", size = 800, mp = "/mnt/monad" },
    ]
    network_bridge = "vmbr0"
    network_tag    = 100
    role           = "samba"
  }
}

template          = "noble-template"
cloudinit_storage = "strix0"
# Enable SSH password auth via vendor-data (upload first: task pve:snippet HOST=user@hod)
# cloudinit_vendor_snippet = "strix0:snippets/password-auth.yml"

virtual_machines = {
  "test" = {
    target_node    = "hod"
    vmid           = 910
    vm_name        = "test-vm"
    cores          = 2
    cpu_type       = "host"
    memory         = 4096
    network_bridge = "vmbr100"
    network_tag    = 0
    disk_size      = 32
    # Kept off: hod has little memory to spare (start it by hand or set "running" when testing)
    power_state = "stopped"
  }
}

containers = {
  "test-nixos" = {
    target_node = "yesod"
    vmid        = 911
    hostname    = "test-nixos"
    ostemplate  = "strix0:vztmpl/nixos-26.11-358009297-lxc-proxmox_amd64.tar.xz"
    cores       = 2
    memory      = 2048
    rootfs_size = 16
    network_tag = 100
    onboot      = false
    protection  = false
  }
  "test-debian" = {
    target_node    = "hod"
    vmid           = 912
    hostname       = "test-debian"
    ostemplate     = "strix0:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
    cores          = 2
    memory         = 1024
    rootfs_size    = 16
    network_bridge = "vmbr100"
    onboot         = false
    protection     = false
  }
}

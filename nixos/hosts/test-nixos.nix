{
  imports = [ ../modules/samba.nix ];

  system.stateVersion = "26.11";

  systemd.tmpfiles.rules = [ "d /mnt/monad 0777 root root -" ];
}

{ config, pkgs, ... }:
let
  cfg = config.services.nextcloud;
in
{
  fileSystems.${cfg.datadir} = {
    device = "/mnt/monad/nextcloud";
    fsType = "none";
    options = [ "bind" ];
  };

  services.nextcloud = {
    enable = true;
    package = pkgs.nextcloud35;
    hostName = "athanor.tail4a681d.ts.net";
    https = true;
    datadir = "/var/www/html";
    database.createLocally = true;
    config.dbtype = "pgsql";
    fastcgiTimeout = 3600;
    phpOptions = {
      "max_execution_time" = 3600;
      "max_input_time" = 3600;
      "opcache.interned_strings_buffer" = 32;
      "opcache.jit" = 1255;
      "opcache.jit_buffer_size" = "8M";
    };
    poolSettings = {
      "pm" = "dynamic";
      "pm.max_children" = 12;
      "pm.start_servers" = 2;
      "pm.min_spare_servers" = 1;
      "pm.max_spare_servers" = 3;
      "pm.max_requests" = 500;
    };
    settings = {
      log_type = "file";
      maintenance_window_start = 19;
      "overwrite.cli.url" = "https://${cfg.hostName}";
      overwriteprotocol = "https";
      "profile.enabled" = true;
      trusted_proxies = [ "127.0.0.1" ];
    };
  };

  services.nginx.virtualHosts.${cfg.hostName}.listen = [
    {
      addr = "127.0.0.1";
      port = 80;
    }
  ];

  services.postgresql = {
    package = pkgs.postgresql_18;
    initdbArgs = [
      "--locale=C.UTF-8"
      "--encoding=UTF8"
    ];
  };

  services.tailscale = {
    enable = true;
    interfaceName = "userspace-networking";
  };
  systemd.services.tailscaled.serviceConfig.Restart = "always";
}

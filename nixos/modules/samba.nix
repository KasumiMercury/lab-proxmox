{
  users.users.mercury = {
    isNormalUser = true;
    uid = 1000;
    group = "mercury";
  };
  users.groups.mercury.gid = 1000;

  services.samba = {
    enable = true;
    openFirewall = true;
    winbindd.enable = false;
    settings = {
      global = {
        "workgroup" = "WORKGROUP";
        "server string" = "%h server (Samba)";
        "server role" = "standalone server";
        "map to guest" = "bad user";
        "load printers" = "no";
        "disable spoolss" = "yes";
      };
      shared = {
        "path" = "/mnt/monad";
        "writable" = "yes";
        "force user" = "mercury";
        "force group" = "mercury";
      };
    };
  };

  services.samba-wsdd = {
    enable = true;
    openFirewall = true;
  };
}

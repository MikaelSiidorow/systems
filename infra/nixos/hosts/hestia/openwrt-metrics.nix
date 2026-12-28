{ config, pkgs, ... }:
{
  # Cerberus is already pinned by ares-port.nix.
  programs.ssh.knownHosts.hermes = {
    hostNames = [ "192.168.67.2" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJRPuUu53OWnvg4PkCnHMVWc5ibkZsERwdmw1smMRg7X";
  };

  # Not DynamicUser: that moves a preserved runtime directory under
  # /run/private, which Alloy cannot read.
  users.users.openwrt-metrics = {
    isSystemUser = true;
    group = "openwrt-metrics";
  };
  users.groups.openwrt-metrics = { };

  # Alloy scrapes before the first timer run creates the runtime directory.
  systemd.tmpfiles.rules = [ "d /run/openwrt-metrics 0755 openwrt-metrics openwrt-metrics -" ];

  systemd.services.openwrt-metrics = {
    description = "Collect OpenWrt counters for Alloy";
    path = [ pkgs.openssh ];
    serviceConfig = {
      Type = "oneshot";
      User = "openwrt-metrics";
      LoadCredential = "router-key:${config.sops.secrets.router-deploy-ssh-key.path}";
      RuntimeDirectory = "openwrt-metrics";
      RuntimeDirectoryPreserve = "yes";
      ExecStart = "${pkgs.python3}/bin/python3 ${./openwrt-metrics.py}";
    };
  };

  systemd.timers.openwrt-metrics = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "30s";
      OnUnitActiveSec = "1min";
      AccuracySec = "5s";
    };
  };
}

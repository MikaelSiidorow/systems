{ config, pkgs, ... }:
{
  # Cerberus is already pinned by ares-port.nix.
  programs.ssh.knownHosts.hermes = {
    hostNames = [ "192.168.67.2" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJRPuUu53OWnvg4PkCnHMVWc5ibkZsERwdmw1smMRg7X";
  };

  systemd.services.openwrt-metrics = {
    description = "Collect OpenWrt counters for Alloy";
    path = [ pkgs.openssh ];
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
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

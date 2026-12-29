{
  pkgs,
  username,
  ...
}:
let
  configFile = pkgs.writeText "ops-metrics.json" (
    builtins.toJSON {
      mqttHost = "127.0.0.1";
      mqttPort = 1883;
      stateTopic = "hestia/ops/status";
      availabilityTopic = "hestia/ops/availability";
      intervalSeconds = 30;
      t3Database = "/home/${username}/.t3/userdata/statev2.sqlite";
      aresStandby = "/run/ares-port/standby";
      gatusUrl = "https://status.miksu.app/api/v1/endpoints/statuses?page=1&pageSize=1";
      # phobos-t3.nix defines the host. One connection stays open between
      # polls, so ares doesn't log a new pair of SSH sessions every 30 s.
      heavyCommand = [
        "${pkgs.openssh}/bin/ssh"
        "-o"
        "BatchMode=yes"
        "-o"
        "ConnectTimeout=3"
        "-o"
        "ServerAliveInterval=10"
        "-o"
        "ServerAliveCountMax=2"
        "-o"
        "ControlMaster=auto"
        "-o"
        "ControlPersist=90"
        "-o"
        "ControlPath=/run/ops-metrics/ssh"
        "phobos"
        "heavy status"
      ];
    }
  );
in
{
  systemd.services.ops-metrics = {
    description = "Publish T3, heavy, host and Gatus status to MQTT for Home Assistant";
    wantedBy = [ "multi-user.target" ];
    after = [
      "mosquitto.service"
      "network-online.target"
    ];
    wants = [
      "mosquitto.service"
      "network-online.target"
    ];
    # ProxyJump runs ssh from PATH.
    path = [ pkgs.openssh ];
    environment.OPS_METRICS_CONFIG = "${configFile}";
    serviceConfig = {
      # T3's database and the phobos SSH key are readable only by this user.
      User = username;
      RuntimeDirectory = "ops-metrics";
      RuntimeDirectoryMode = "0700";
      ExecStart = "${pkgs.python3.withPackages (ps: [ ps.paho-mqtt ])}/bin/python3 ${./ops-metrics.py}";
      Restart = "always";
      RestartSec = 5;
      MemoryMax = "96M";
      Nice = 10;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = "read-only";
      ProtectSystem = "strict";
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
    };
  };
}

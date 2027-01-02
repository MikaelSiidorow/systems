# Saha as a service (MikaelSiidorow/saha's services.saha): its ingest, web
# app and Hirsi's replicator and syncer, on the system's Postgres, in place
# of the dev stack. saha.nix's exporter sends it every agent's OTLP, with
# the token this registers. The app and the syncer listen on loopback;
# Caddy serves them on the tailnet address only, at saha.miksu.app (a
# Headscale record for that address, olympus/headscale.nix).
{
  config,
  inputs,
  lib,
  pkgs,
  username,
  ...
}:
let
  system = pkgs.stdenv.hostPlatform.system;
  nodejs_26 = inputs.node-runtime.legacyPackages.${system}.nodejs_26;
  host = "saha.miksu.app";
  tailnet = "100.64.0.3";
  # The syncer's: its client asks for it on the page's host, at this port.
  syncerPort = 4868;
in
{
  imports = [
    inputs.saha.nixosModules.default
    ./saha-agents.nix
  ];

  # Saha receives this host's T3 thread IDs. The hosted chooser also needs the environment.
  systemd.services.saha-web.environment.SAHA_T3_ENVIRONMENT_ID =
    "d1993fc6-27c2-4161-b32d-1b2ea5d94935";

  # The resources collector uses the host Node, while web and migrations
  # use the runtime from Saha's own package set.
  nixpkgs.overlays = [ (_: _: { inherit nodejs_26; }) ];

  services.saha = {
    webPackage = inputs.saha.packages.${system}.saha-web.override { inherit nodejs_26; };
    enable = true;
    origin = "https://${host}";
    ingest.tokenFile = config.sops.secrets.saha-ingest-token.path;
    # The user every session from the dev stack belongs to: its data moves
    # over, and new sessions join it.
    ingest.login = "dev";
    resources = {
      enable = true;
      user = username;
      sessionIds = true;
      device = "nvme0n1";
      smart = true;
      # Samsung PM9A1 512 GB (Lenovo OEM MZVL2512HCJQ-00BL7), estimated endurance.
      ratedTBW = 300;
      dailyWriteGiB = 100;
      windows = {
        prometheus = "https://grafana.miksu.app/api/datasources/proxy/uid/prometheus/api/v1";
        dailyWriteGiB = 100;
      };
    };
    archive.keepDays = 90;
    # Saha's own spans and Hirsi's, to the cluster's Tempo and Prometheus
    # through Alloy's services receiver (monitoring.nix).
    otlpEndpoint = "http://127.0.0.1:4320";
  };
  # A new token registers its hash again, or the exporter's next export with
  # it is refused (saha.nix restarts the exporter).
  sops.secrets.saha-ingest-token.restartUnits = [ "saha-migrate.service" ];
  services.postgresql.package = pkgs.postgresql_18;

  # The sampler shares the agent user's uid. Cleaning up Node processes
  # can give it a clean SIGTERM exit even though sampling should continue.
  systemd.services.saha-resources.serviceConfig.Restart = lib.mkForce "always";

  # Let interactive work go first during catch-up. Podman puts the actual
  # workloads in separate scopes, so move those too. PostgreSQL and Alloy
  # serve other clients and keep their usual priority.
  systemd.slices.saha.sliceConfig.IOWeight = 50;
  systemd.services.saha-ingest.serviceConfig = {
    Slice = "saha.slice";
    IOSchedulingClass = "best-effort";
    IOSchedulingPriority = 7;
  };
  virtualisation.oci-containers.containers = {
    saha-hirsi.extraOptions = [ "--cgroup-parent=saha.slice" ];
    saha-hirsi-syncer.extraOptions = [ "--cgroup-parent=saha.slice" ];
  };

  # Tells Gatus every 5 minutes whether the ingest answers; Gatus alerts when
  # it doesn't, or when the reports stop. An unauthenticated export must get
  # 401 back. This checks HTTP liveness only, without writing any telemetry.
  sops.secrets.gatus-hestia-token = {
    sopsFile = ../../../../k8s/gatus/gatus-hestia-token.sops.yaml;
    key = "stringData/token";
  };
  sops.templates."gatus-hestia-header".content =
    "Authorization: Bearer ${config.sops.placeholder.gatus-hestia-token}";
  systemd.services.saha-ingest-heartbeat = {
    description = "Report the Saha ingest's health to Gatus";
    path = [ pkgs.curl ];
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      LoadCredential = "header:${config.sops.templates."gatus-hestia-header".path}";
    };
    script = ''
      code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 -X POST \
        http://${config.services.saha.ingest.address}/v1/traces) || true
      if [ "$code" = 401 ]; then
        query="success=true"
      else
        query="success=false&error=ingest+answered+$code"
      fi
      curl -fsS --max-time 10 --retry 2 --retry-max-time 30 -o /dev/null -X POST \
        -H @"$CREDENTIALS_DIRECTORY/header" \
        "https://status.miksu.app/api/v1/endpoints/hestia_saha-ingest/external?$query"
    '';
  };
  systemd.timers.saha-ingest-heartbeat = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2m";
      OnUnitActiveSec = "5m";
    };
  };

  security.acme.certs.${host} = {
    dnsProvider = "cloudflare";
    dnsResolver = "1.1.1.1:53";
    credentialFiles.CF_DNS_API_TOKEN_FILE = config.sops.secrets.cloudflare-dns-api-token.path;
  };
  services.caddy.virtualHosts = {
    "https://${host}" = {
      useACMEHost = host;
      extraConfig = ''
        bind ${tailnet}
        reverse_proxy 127.0.0.1:${toString config.services.saha.web.port}
      '';
    };
    "https://${host}:${toString syncerPort}" = {
      useACMEHost = host;
      extraConfig = ''
        bind ${tailnet}
        reverse_proxy 127.0.0.1:${toString syncerPort}
      '';
    };
    # The old address. The syncer takes only the new origin, so a page served
    # here couldn't sync: send bookmarks to the new one instead.
    "https://hestia.vpn.miksu.app:5183" = {
      useACMEHost = "hestia.vpn.miksu.app";
      extraConfig = ''
        bind ${tailnet}
        redir https://${host}{uri} permanent
      '';
    };
  };
  # 443 is open on tailscale0 already (reverse-proxy.nix).
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [
    5183
    syncerPort
  ];
}

# Saha as a service (MikaelSiidorow/saha's services.saha): its ingest, web
# app and Hirsi's replicator and syncer, on the system's Postgres, in place
# of the dev stack. saha.nix's exporter sends it every agent's OTLP, with
# the token this registers. The app and the syncer listen on loopback;
# Caddy serves them on the tailnet address only, at saha.miksu.app (a
# Headscale record for that address, olympus/headscale.nix).
{
  config,
  inputs,
  pkgs,
  ...
}:
let
  host = "saha.miksu.app";
  tailnet = "100.64.0.3";
  # The syncer's: its client asks for it on the page's host, at this port.
  syncerPort = 4868;
in
{
  imports = [ inputs.saha.nixosModules.default ];

  services.saha = {
    enable = true;
    origin = "https://${host}";
    ingest.tokenFile = config.sops.secrets.saha-ingest-token.path;
    # The user every session from the dev stack belongs to: its data moves
    # over, and new sessions join it.
    ingest.login = "dev";
    archive.keepDays = 90;
    # Saha's own spans and Hirsi's, to the cluster's Tempo and Prometheus
    # through Alloy's services receiver (monitoring.nix).
    otlpEndpoint = "http://127.0.0.1:4320";
  };
  # A new token registers its hash again, or the exporter's next export with
  # it is refused (saha.nix restarts the exporter).
  sops.secrets.saha-ingest-token.restartUnits = [ "saha-migrate.service" ];
  services.postgresql.package = pkgs.postgresql_18;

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

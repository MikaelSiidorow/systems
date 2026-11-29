# Saha as a service (MikaelSiidorow/saha's services.saha): its ingest, web
# app and Hirsi's replicator and syncer, on the system's Postgres, in place
# of the dev stack. saha.nix's exporter sends it every agent's OTLP, with
# the token this registers. The app and the syncer listen on loopback;
# Caddy serves them on the tailnet address only.
{
  config,
  inputs,
  pkgs,
  ...
}:
let
  host = "hestia.vpn.miksu.app";
  tailnet = "100.64.0.3";
  # The app's, and the syncer's: its client asks for it on the page's host.
  ports = [
    5183
    4868
  ];
in
{
  imports = [ inputs.saha.nixosModules.default ];

  services.saha = {
    enable = true;
    origin = "https://${host}:5183";
    ingest.tokenFile = config.sops.secrets.saha-ingest-token.path;
    # The user every session from the dev stack belongs to: its data moves
    # over, and new sessions join it.
    ingest.login = "dev";
    archive.keepDays = 90;
  };
  # A new token registers its hash again, or the exporter's next export with
  # it is refused (saha.nix restarts the exporter).
  sops.secrets.saha-ingest-token.restartUnits = [ "saha-migrate.service" ];
  services.postgresql.package = pkgs.postgresql_18;

  services.caddy.virtualHosts = builtins.listToAttrs (
    map (port: {
      name = "https://${host}:${toString port}";
      value = {
        useACMEHost = host;
        extraConfig = ''
          bind ${tailnet}
          reverse_proxy 127.0.0.1:${toString port}
        '';
      };
    }) ports
  );
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = ports;
}

# Nightly restic backup to Hestia's append-only rest-server
# (docs/adr/0003-backups-with-restic.md).
{ config, pkgs, ... }:
let
  rejectOffTailnet = "-d 100.64.0.3/32 -p tcp --dport 8000 ! -o tailscale0 -j REJECT --reject-with tcp-reset";
in
{
  sops.secrets.restic-password = { };
  sops.secrets.restic-rest-server-password = { };
  sops.templates."restic-rest-server.env".content = ''
    RESTIC_REST_USERNAME=olympus
    RESTIC_REST_PASSWORD=${config.sops.placeholder.restic-rest-server-password}
  '';

  services.restic.backups.hestia = {
    repository = "rest:http://100.64.0.3:8000/olympus/";
    passwordFile = config.sops.secrets.restic-password.path;
    environmentFile = config.sops.templates."restic-rest-server.env".path;
    initialize = true;
    # restic streams pg_dumpall's output (every database and role) straight
    # into the snapshot, so no dump touches the disk. If pg_dumpall fails,
    # restic saves no snapshot and the unit fails. env -u keeps the
    # rest-server login away from the postgres process.
    command = [
      "${pkgs.coreutils}/bin/env"
      "-u"
      "RESTIC_REST_USERNAME"
      "-u"
      "RESTIC_REST_PASSWORD"
      "${pkgs.util-linux}/bin/runuser"
      "-u"
      "postgres"
      "--"
      "${config.services.postgresql.package}/bin/pg_dumpall"
    ];
    extraBackupArgs = [ "--stdin-filename=postgres.sql" ];
    # Hestia prunes; the rest-server is append-only, so olympus cannot.
    pruneOpts = [ ];
    timerConfig = {
      # In UTC: 03:00 Helsinki time is skipped on the spring clock change.
      OnCalendar = "*-*-* 01:00:00 UTC";
      RandomizedDelaySec = "10m";
      Persistent = true;
    };
  };

  systemd.services.restic-backups-hestia = {
    after = [
      "postgresql.service"
      "tailscaled.service"
    ];
    requires = [ "postgresql.service" ];
  };

  # The rest-server login is HTTP basic auth over plain HTTP, safe only inside
  # the tailnet. Reject the repository address on any other interface, e.g. if
  # tailscaled is down and its route is gone.
  networking.firewall = {
    extraCommands = ''
      iptables -w -D OUTPUT ${rejectOffTailnet} 2>/dev/null || true
      iptables -w -I OUTPUT ${rejectOffTailnet}
    '';
    extraStopCommands = ''
      iptables -w -D OUTPUT ${rejectOffTailnet} 2>/dev/null || true
    '';
  };
}

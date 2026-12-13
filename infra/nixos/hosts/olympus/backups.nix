# Nightly restic backup to Hestia's append-only rest-server
# (docs/adr/0003-backups-with-restic.md).
{ config, pkgs, ... }:
let
  sqlite = "${pkgs.sqlite}/bin/sqlite3";
  headscale = config.services.headscale.settings;
  pvcStorage = "/var/lib/rancher/k3s/storage";
  # Consistent SQLite copies for the state backup, removed after each run.
  stateCopies = "/var/cache/restic-state";
  rejectOffTailnet = "-d 100.64.0.3/32 -p tcp --dport 8000 ! -o tailscale0 -j REJECT --reject-with tcp-reset";
  reportToGatus = endpoint: ''
    if [ "$SERVICE_RESULT" = success ]; then
      query="success=true"
    else
      query="success=false&error=$SERVICE_RESULT"
    fi
    # Bounded to about 40 s, well inside systemd's 90 s stop timeout.
    ${pkgs.curl}/bin/curl -fsS --max-time 10 --retry 2 --retry-max-time 30 -o /dev/null -X POST \
      -H @${config.sops.templates."gatus-backup-header".path} \
      "https://status.miksu.app/api/v1/endpoints/${endpoint}/external?$query" \
      || echo "Could not report the backup result to Gatus" >&2
  '';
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

  services.restic.backups.hestia-katalyst = {
    repository = "rest:http://100.64.0.3:8000/olympus/";
    passwordFile = config.sops.secrets.restic-password.path;
    environmentFile = config.sops.templates."restic-rest-server.env".path;
    initialize = true;
    # Resolve the local-path PV directory dynamically so a recreated PVC stays covered.
    dynamicFilesFrom = ''
      #!${pkgs.runtimeShell}
      set -euo pipefail
      shopt -s nullglob
      dirs=(/var/lib/rancher/k3s/storage/pvc-*_katalyst_rustfs-data)
      if [ "''${#dirs[@]}" -eq 0 ]; then
        echo "No katalyst rustfs-data PVC directory found under /var/lib/rancher/k3s/storage" >&2
        exit 1
      fi
      printf '%s\n' "''${dirs[@]}"
    '';
    extraBackupArgs = [ "--tag=katalyst-rustfs" ];
    pruneOpts = [ ];
    timerConfig = {
      OnCalendar = "*-*-* 01:15:00 UTC";
      RandomizedDelaySec = "10m";
      Persistent = true;
    };
  };

  # Headscale's keys and database, Gatus's history and wger's uploads. Both
  # SQLite databases are copied with `.backup` first, so each snapshot holds
  # a consistent copy even while Headscale and Gatus keep writing.
  services.restic.backups.hestia-state = {
    repository = "rest:http://100.64.0.3:8000/olympus/";
    passwordFile = config.sops.secrets.restic-password.path;
    environmentFile = config.sops.templates."restic-rest-server.env".path;
    initialize = true;
    backupPrepareCommand = ''
      #!${pkgs.runtimeShell}
      set -euo pipefail
      shopt -s nullglob
      # sqlite3 would create a missing database and back up an empty one.
      copy_db() {
        if [ ! -s "$1" ]; then
          echo "Missing database $1" >&2
          exit 1
        fi
        ${sqlite} "$1" ".backup $2"
      }
      rm -rf ${stateCopies}
      install -d -m 700 ${stateCopies}
      copy_db ${headscale.database.sqlite.path} ${stateCopies}/headscale.sqlite
      gatus=(${pvcStorage}/pvc-*_gatus_gatus-data)
      if [ "''${#gatus[@]}" -ne 1 ]; then
        echo "Expected one gatus-data PVC directory, found ''${#gatus[@]}" >&2
        exit 1
      fi
      copy_db "''${gatus[0]}/gatus.db" ${stateCopies}/gatus.sqlite
    '';
    dynamicFilesFrom = ''
      #!${pkgs.runtimeShell}
      set -euo pipefail
      shopt -s nullglob
      keys=(${headscale.noise.private_key_path} ${headscale.derp.server.private_key_path})
      media=(${pvcStorage}/pvc-*_wger_wger-media)
      for key in "''${keys[@]}"; do
        if [ ! -s "$key" ]; then
          echo "Missing Headscale key $key" >&2
          exit 1
        fi
      done
      if [ "''${#media[@]}" -ne 1 ]; then
        echo "Expected one wger-media PVC directory, found ''${#media[@]}" >&2
        exit 1
      fi
      printf '%s\n' ${stateCopies} "''${keys[@]}" "''${media[0]}"
    '';
    backupCleanupCommand = "rm -rf ${stateCopies}";
    extraBackupArgs = [ "--tag=state" ];
    pruneOpts = [ ];
    timerConfig = {
      OnCalendar = "*-*-* 01:30:00 UTC";
      RandomizedDelaySec = "10m";
      Persistent = true;
    };
  };

  # Gatus's push token, read from the same file Flux gives Gatus.
  sops.secrets.gatus-backup-token = {
    sopsFile = ../../../../k8s/gatus/gatus-backup-token.sops.yaml;
    key = "stringData/token";
  };
  sops.templates."gatus-backup-header".content =
    "Authorization: Bearer ${config.sops.placeholder.gatus-backup-token}";

  systemd.services.restic-backups-hestia = {
    after = [
      "postgresql.service"
      "tailscaled.service"
    ];
    requires = [ "postgresql.service" ];
    # Report every run to Gatus, which alerts on Telegram on a failure or
    # when no report arrives for 26 hours. A failed report doesn't fail the
    # backup; the missing heartbeat catches it.
    postStop = reportToGatus "backups_olympus-postgres";
  };

  systemd.services.restic-backups-hestia-katalyst = {
    after = [
      "k3s.service"
      "tailscaled.service"
    ];
    postStop = reportToGatus "backups_olympus-katalyst";
  };

  systemd.services.restic-backups-hestia-state = {
    after = [
      "headscale.service"
      "k3s.service"
      "tailscaled.service"
    ];
    postStop = reportToGatus "backups_olympus-state";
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

{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Branch before stripping content. Only the archive needs all the plumbing.
  saha =
    component:
    lib.optionalString config.services.saha-export.enable "otelcol.processor.${component}.saha.input, ";
  energyScrape = lib.optionalString config.services.hestiaEnergyMetrics.enable ''

    prometheus.scrape "energy" {
      targets = [{
        "__address__" = "127.0.0.1:${toString config.services.hestiaEnergyMetrics.port}",
        "job"         = "energy-metrics",
        "instance"    = "hestia",
      }]
      scrape_interval = "15s"
      forward_to      = [otelcol.receiver.prometheus.default.receiver]
    }
  '';
in
{
  # Ships host metrics and the journal over OTLP to the cluster Alloy on
  # olympus (tailnet only), so a freeze is visible from outside the host.
  # Local agents send OTLP to 127.0.0.1:4318 and share the same disk queue;
  # their raw OTLP is also archived in /var/lib/alloy/archive.
  services.alloy.enable = true;

  # Turn off Saha's exporter during a long outage. Once its queue fills,
  # Alloy drops new batches and logs an error for each one.
  services.saha-export.enable = true;

  # otelcol.storage.file and otelcol.exporter.file are public preview.
  services.alloy.extraFlags = [ "--stability.level=public-preview" ];
  services.alloy.checkConfigFlags = [ "--stability.level=public-preview" ];

  environment.etc."alloy/config.alloy".text = ''
    prometheus.exporter.unix "host" {
      enable_collectors = ["systemd"]

      textfile {
        directory = "/run/openwrt-metrics"
      }

      // Restart counts catch a crash loop, which reads as mostly active.
      systemd {
        enable_restarts = true
      }
    }

    discovery.relabel "host" {
      targets = prometheus.exporter.unix.host.targets

      // Matches the cluster node exporter's job, so the stock node alerts and
      // dashboards cover hestia too.
      rule {
        target_label = "job"
        replacement  = "node-exporter"
      }

      rule {
        target_label = "instance"
        replacement  = "hestia"
      }
    }

    prometheus.scrape "host" {
      targets         = discovery.relabel.host.output
      scrape_interval = "15s"
      forward_to      = [otelcol.receiver.prometheus.default.receiver]
    }
    ${energyScrape}

    otelcol.receiver.prometheus "default" {
      output {
        metrics = [otelcol.processor.batch.default.input]
      }
    }

    loki.relabel "journal" {
      forward_to = []

      rule {
        source_labels = ["__journal__systemd_unit"]
        target_label  = "unit"
      }

      rule {
        source_labels = ["__journal_priority_keyword"]
        target_label  = "level"
      }
    }

    loki.source.journal "default" {
      max_age       = "12h"
      relabel_rules = loki.relabel.journal.rules
      labels        = {job = "systemd-journal", instance = "hestia"}
      forward_to    = [otelcol.receiver.loki.default.receiver]
    }

    // Also hints the cluster's otelcol.exporter.loki to keep these labels.
    otelcol.receiver.loki "default" {
      output {
        logs = [otelcol.processor.batch.default.input]
      }
    }

    otelcol.receiver.otlp "agents" {
      http {
        endpoint = "127.0.0.1:4318"
      }

      output {
        metrics = [otelcol.processor.batch.archive.input, ${saha "batch"}otelcol.processor.batch.default.input]
        logs    = [otelcol.processor.batch.archive.input, ${saha "filter"}otelcol.processor.attributes.content.input]
        traces  = [otelcol.processor.batch.archive.input, otelcol.processor.filter.t3code.input]
      }
    }

    // Saha's own telemetry (saha-service.nix): its web app's spans and Hirsi's
    // replicator's and syncer's spans and metrics. Apart from the agents' receiver, so it
    // stays out of the archive and out of Saha's ingest, which hold agent
    // sessions. Neither sends content: the app drops page queries and posts
    // only numbers from the browser; Hirsi's spans hold positions and counts.
    otelcol.receiver.otlp "services" {
      http {
        endpoint = "127.0.0.1:4320"
      }

      output {
        metrics = [otelcol.processor.batch.default.input]
        traces  = [otelcol.processor.batch.default.input]
      }
    }

    ${import ../../../../modules/agent-telemetry-alloy.nix "/var/lib/alloy/archive"}

    // T3 traces everything (~88k spans/h, mostly sqlite, git and housekeeping;
    // upstream t3code#28196). Keep only its turn spans, which Claude and Codex
    // spans parent to. Other services pass untouched.
    otelcol.processor.filter "t3code" {
      error_mode = "ignore"

      traces {
        span = [
          `resource.attributes["service.name"] == "t3code-server" and not IsMatch(name, "^((ProviderTurnStartService|RunExecutionService|ClaudeAdapterV2|ClaudeAgentSdkQueryRunner|CodexAdapterV2|orchestrationV2\\.dispatch)\\.|CodexAppServer)")`,
        ]
      }

      output {
        traces = [${saha "filter"}otelcol.processor.filter.content.input]
      }
    }

    otelcol.processor.batch "default" {
      output {
        metrics = [otelcol.exporter.otlphttp.cluster.input]
        logs    = [otelcol.exporter.otlphttp.cluster.input]
        traces  = [otelcol.exporter.otlphttp.cluster.input]
      }
    }

    // Lives under /var/lib/alloy/data-alloy; compaction gives the disk back
    // once a backlog drains.
    otelcol.storage.file "queue" {
      compaction {
        on_start   = true
        on_rebound = true
      }
    }

    // WireGuard encrypts the tailnet hop. During a cluster or tailnet outage
    // batches wait on disk and retry for a day instead of being dropped after
    // the default 5 minutes. Host data alone is ~45k batches (~800 MB) a day,
    // so the queue holds about two. One consumer drains in order, since
    // Prometheus rejects out-of-order samples.
    otelcol.exporter.otlphttp "cluster" {
      client {
        endpoint = "http://100.64.0.1:4318"
      }

      sending_queue {
        queue_size    = 100000
        num_consumers = 1
        storage       = otelcol.storage.file.queue.handler
      }

      retry_on_failure {
        max_elapsed_time = "24h"
      }
    }
  '';

  # Monitoring must not add to the memory pressure it is there to report.
  systemd.services.alloy.serviceConfig.MemoryMax = "256M";

  # The archive holds prompts and tool output: 0700 directories, 0600 files.
  systemd.services.alloy.serviceConfig.UMask = "0077";

  # RAPL energy counters are root-only (CVE-2020-8694); let Alloy read them, so
  # the rapl collector reports CPU package power. Alloy re-serves them on
  # 127.0.0.1:12345 to any local user, at roughly 60 ms per sample, far coarser
  # than a Platypus-style attack needs.
  users.groups.rapl = { };
  systemd.services.alloy.serviceConfig.SupplementaryGroups = [ "rapl" ];
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="powercap", KERNEL=="intel-rapl:*", RUN+="${pkgs.coreutils}/bin/chgrp rapl /sys%p/energy_uj", RUN+="${pkgs.coreutils}/bin/chmod g+r /sys%p/energy_uj"
  '';
}

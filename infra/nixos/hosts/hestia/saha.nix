{
  config,
  lib,
  username,
  ...
}:
{
  # monitoring.nix routes agent telemetry here before stripping content.
  options.services.saha-export.enable = lib.mkEnableOption "sending agent telemetry from Hestia's Alloy to Saha's local ingest";

  config = lib.mkIf config.services.saha-export.enable {
    # Must match the hash Saha stores for its ingest user. Owned by the user
    # so Saha's dev tooling can read the same copy.
    sops.secrets.saha-ingest-token = {
      sopsFile = ../../../secrets/saha.yaml;
      owner = username;
      mode = "0400";
      restartUnits = [ "alloy.service" ];
    };

    systemd.services.alloy.serviceConfig.LoadCredential = [
      "saha-ingest-token:${config.sops.secrets.saha-ingest-token.path}"
    ];

    environment.etc."alloy/config.alloy".text = ''
      // Match Saha's spans::kept before the disk queue. The shared T3
      // filter already selects turn spans. run_sampling_request gives cwd.
      otelcol.processor.filter "saha" {
        error_mode = "ignore"

        traces {
          span = [
            `resource.attributes["service.name"] == "t3code-server" and name == "ClaudeAgentSdkQueryRunner.trackDescendants"`,
            `IsMatch(resource.attributes["service.name"], "^(codex_exec|codex-app-server|codex_cli_rs|T3 Code)$") and attributes["conversation.id"] == nil and name != "run_sampling_request"`,
          ]
        }

        // Stream fragments become "other" rows that the timeline never
        // reads. Keep completions, usage, errors and unfamiliar shapes.
        logs {
          log_record = [
            `attributes["event.name"] == "codex.sse_event" and attributes["input_token_count"] == nil and attributes["error.message"] == nil and IsMatch(attributes["event.kind"], "^response\\.(custom_tool_call_input|function_call_arguments|output_text)\\.delta$")`,
          ]
        }

        output {
          logs   = [otelcol.processor.batch.saha.input]
          traces = [otelcol.processor.batch.saha.input]
        }
      }

      // Keep flushing to disk every second, even while the ingest is down.
      otelcol.processor.batch "saha" {
        timeout = "1s"

        output {
          metrics = [otelcol.exporter.otlphttp.saha.input]
          logs    = [otelcol.exporter.otlphttp.saha.input]
          traces  = [otelcol.exporter.otlphttp.saha.input]
        }
      }

      local.file "saha_token" {
        filename  = sys.env("CREDENTIALS_DIRECTORY") + "/saha-ingest-token"
        is_secret = true
      }

      otelcol.auth.bearer "saha" {
        token = local.file.saha_token.content
      }

      // Export only queue depth by signal. Send it straight to the cluster
      // so a blocked Saha receiver cannot hide its own backlog.
      prometheus.scrape "saha_queue" {
        targets = [{
          "__address__" = "127.0.0.1:12345",
          "instance"    = "hestia",
          "job"         = "saha-queue",
        }]
        scrape_interval = "30s"
        forward_to      = [prometheus.relabel.saha_queue.receiver]
      }

      prometheus.relabel "saha_queue" {
        forward_to = [otelcol.receiver.prometheus.default.receiver]
        rule {
          source_labels = ["__name__", "component_id"]
          regex         = "otelcol_exporter_queue_size;otelcol[.]exporter[.]otlphttp[.]saha"
          action        = "keep"
        }
        rule {
          target_label = "__name__"
          replacement  = "saha_export_queue_bytes"
        }
        rule {
          regex  = "__name__|job|instance|data_type"
          action = "labelkeep"
        }
      }

      // While Saha is down, batches wait on disk in their own files (the
      // storage keys them by exporter and signal). At 512 MiB per signal
      // new batches are dropped. Alloy's raw archive covers replay.
      otelcol.exporter.otlphttp "saha" {
        client {
          endpoint = "http://127.0.0.1:4319"
          auth     = otelcol.auth.bearer.saha.handler
        }

        sending_queue {
          sizer         = "bytes"
          queue_size    = 536870912
          // A retry can occupy one worker while the other keeps sending.
          num_consumers = 2
          storage       = otelcol.storage.file.queue.handler

          // Coalesce queued writes that contend for the same session locks.
          // Flush at 1 MiB or after 4s. Match Saha's 16 MiB body limit:
          // a lower split limit would drop large indivisible records.
          batch {
            sizer         = "bytes"
            min_size      = 1048576
            max_size      = 16777216
            flush_timeout = "4s"
          }
        }

        retry_on_failure {
          max_elapsed_time = "6h"
        }
      }
    '';
  };
}

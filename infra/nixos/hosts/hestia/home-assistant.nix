{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  unstablePkgs = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  digitransitQuery = builtins.toJSON {
    query = ''
      {
        stop(id: "HSL:2215221") {
          lat
          lon
          stoptimesWithoutPatterns(numberOfDepartures: 6) {
            serviceDay
            scheduledDeparture
            realtimeDeparture
            departureDelay
            realtime
            realtimeState
            headsign
            trip {
              gtfsId
              route {
                gtfsId
                shortName
              }
              # HSL leaves coordinates out here; the bus's GPS comes from MQTT.
              pattern {
                stops {
                  gtfsId
                }
                vehiclePositions {
                  vehicleId
                  stopRelationship {
                    stop {
                      gtfsId
                    }
                  }
                  trip {
                    gtfsId
                  }
                }
              }
            }
          }
        }
      }
    '';
  };
in
{
  # Home Assistant moves faster than the NixOS stable release. Replace only
  # its stable module and package while keeping the rest of Hestia on stable.
  disabledModules = [ "services/home-automation/home-assistant.nix" ];
  imports = [
    "${inputs.nixpkgs-unstable}/nixos/modules/services/home-automation/home-assistant.nix"
    ./information-display.nix
    ./location-history.nix
    ./notifications.nix
  ];

  services.home-assistant = {
    enable = true;
    package = unstablePkgs.home-assistant.overrideAttrs (_: {
      doInstallCheck = false;
    });

    # Integrations added through the UI still need their Python dependencies
    # declared here.
    extraComponents = [
      "cast"
      "luci"
      "met"
      "mqtt"
      "remote_calendar"
      "rest"
      "roborock"
      "sonos"
      "template"
    ];
    config = {
      default_config = { };
      "automation ui" = "!include automations.yaml";
      "scene ui" = "!include scenes.yaml";
      "script ui" = "!include scripts.yaml";
      homeassistant = {
        name = "Home";
        time_zone = "Europe/Helsinki";
        unit_system = "metric";
        internal_url = "http://ha.home.arpa";
        external_url = "https://ha.miksu.app";
      };
      lovelace.dashboards.information-display = {
        mode = "yaml";
        filename = "ui-lovelace.yaml";
        title = "Information display";
        icon = "mdi:view-dashboard-outline";
        show_in_sidebar = true;
        require_admin = false;
      };
      # The Sonos speakers are reachable from Hestia, but SSDP discovery does not
      # cross the current Wi-Fi/Ethernet path reliably. Their DHCP reservations
      # own these IPs: the Ray, then the kitchen Era 100 SL.
      sonos.media_player.hosts = [
        "192.168.67.220"
        "192.168.67.221"
      ];

      # The Roborock app remains the schedule owner. Mirror its schedule here
      # only so the information display can show the next planned run.
      template = [
        {
          triggers = [
            {
              trigger = "homeassistant";
              event = "start";
            }
            {
              trigger = "time_pattern";
              minutes = "0";
            }
            {
              trigger = "state";
              entity_id = "weather.home";
            }
          ];
          actions = [
            {
              condition = "template";
              value_template = "{{ has_value('weather.home') }}";
            }
            {
              action = "weather.get_forecasts";
              target.entity_id = "weather.home";
              data.type = "daily";
              response_variable = "daily_weather";
            }
          ];
          sensor = [
            {
              name = "Home weather today";
              unique_id = "home_weather_today";
              default_entity_id = "sensor.home_weather_today";
              state = "{{ daily_weather['weather.home'].forecast[0].condition }}";
              attributes = {
                high_temperature = "{{ daily_weather['weather.home'].forecast[0].temperature }}";
                low_temperature = "{{ daily_weather['weather.home'].forecast[0].templow }}";
                precipitation_probability = "{{ daily_weather['weather.home'].forecast[0].precipitation_probability | default(none) }}";
                precipitation = "{{ daily_weather['weather.home'].forecast[0].precipitation | default(none) }}";
              };
            }
          ];
        }
        {
          binary_sensor = [
            {
              name = "Washing machine running";
              unique_id = "washing_machine_running";
              default_entity_id = "binary_sensor.washing_machine_running";
              device_class = "running";
              # Idle with the display on draws ~3 W. Most programmes dip to
              # 10 W or below for at most 50 s, but wool soaks at ~3 W for up
              # to 3.5 min, so the off delay has to outlast that.
              state = "{{ states('sensor.washing_machine_plug_power') | float(0) > 10 }}";
              # A plug dropping off Zigbee mid-cycle must not read as finished.
              availability = "{{ has_value('sensor.washing_machine_plug_power') }}";
              delay_off.minutes = 5;
            }
            {
              name = "PC running";
              unique_id = "pc_running";
              default_entity_id = "binary_sensor.pc_running";
              device_class = "running";
              state = "{{ states('sensor.pc_plug_power') | float(0) > 15 }}";
              delay_off.seconds = 30;
            }
          ];
          sensor = [
            {
              name = "Exterminator next scheduled cleaning";
              unique_id = "exterminator_next_scheduled_cleaning";
              default_entity_id = "sensor.exterminator_next_scheduled_cleaning";
              device_class = "timestamp";
              icon = "mdi:calendar-clock";
              state = ''
                {% set weekday = now().weekday() %}
                {% set today_run = today_at('10:00') %}
                {% if weekday in [0, 2, 4] and now() < today_run %}
                  {% set days = 0 %}
                {% else %}
                  {% set offsets = {0: 2, 1: 1, 2: 2, 3: 1, 4: 3, 5: 2, 6: 1} %}
                  {% set days = offsets[weekday] %}
                {% endif %}
                {{ (today_run + timedelta(days=days)).isoformat() }}
              '';
            }
          ];
        }
        {
          triggers = [
            {
              trigger = "homeassistant";
              event = "start";
            }
            {
              trigger = "time_pattern";
              minutes = "/5";
            }
          ];
          actions = [
            {
              action = "calendar.get_events";
              target.entity_id = [
                "calendar.elsa_outlook"
                "calendar.mikael_gcal"
              ];
              data = {
                start_date_time = "{{ today_at().isoformat() }}";
                end_date_time = "{{ (today_at() + timedelta(days=2)).isoformat() }}";
              };
              response_variable = "household_agenda";
            }
          ];
          sensor = [
            {
              name = "Household agenda";
              unique_id = "household_agenda_today";
              default_entity_id = "sensor.household_agenda_today";
              icon = "mdi:calendar-today";
              state = "{{ (household_agenda['calendar.elsa_outlook'].events | count) + (household_agenda['calendar.mikael_gcal'].events | count) }}";
              attributes = {
                elsa_events = "{{ household_agenda['calendar.elsa_outlook'].events }}";
                mikael_events = "{{ household_agenda['calendar.mikael_gcal'].events }}";
              };
            }
          ];
        }
        {
          # GPS of the bus serving the next departure, from HSL's feed bridged
          # into the local broker below. Updates about once a second.
          triggers = [
            {
              trigger = "mqtt";
              topic = "/hfp/v2/journey/ongoing/vp/bus/#";
            }
          ];
          variables.next_vehicle = ''
            {% set next = (state_attr('sensor.pohjantori_departures', 'stoptimesWithoutPatterns') or [])
               | selectattr('trip.route.shortName', 'in', ['111', '113']) | first | default(none) %}
            {{ next.trip.pattern.vehiclePositions | selectattr('trip.gtfsId', 'eq', next.trip.gtfsId)
               | map(attribute='vehicleId') | first | default(none) if next else none }}
          '';
          conditions = [
            {
              condition = "template";
              value_template = ''
                {{ trigger.payload_json.VP.lat is number
                   and next_vehicle == 'HSL:%d/%d' % (trigger.payload_json.VP.oper, trigger.payload_json.VP.veh) }}
              '';
            }
          ];
          sensor = [
            {
              name = "Next bus distance";
              unique_id = "next_bus_distance";
              default_entity_id = "sensor.next_bus_distance";
              icon = "mdi:bus-marker";
              unit_of_measurement = "km";
              state = ''
                {{ distance(trigger.payload_json.VP.lat, trigger.payload_json.VP.long,
                            state_attr('sensor.pohjantori_departures', 'lat'),
                            state_attr('sensor.pohjantori_departures', 'lon')) | round(2) }}
              '';
              attributes = {
                vehicle = "{{ next_vehicle }}";
                updated = "{{ trigger.payload_json.VP.tsi }}";
              };
            }
          ];
        }
      ];

      # ares-port.nix handles both: it opens ares's switch port and sends the
      # magic packet, or shuts Windows down cleanly over SSH. Both sit under
      # one Gaming PC device; HA prefixes their names with the device name.
      mqtt.button =
        map
          (
            button:
            button
            // {
              device = {
                identifiers = [ "ares" ];
                name = "Gaming PC";
                model = "ares";
                # Applied only when HA first creates the device; move it in
                # the UI after that.
                suggested_area = "Bedroom";
              };
            }
          )
          [
            {
              name = "Start";
              unique_id = "ares_wake";
              default_entity_id = "button.start_gaming_pc";
              icon = "mdi:controller";
              command_topic = "hestia/ares/wake";
            }
            {
              name = "Shut down";
              unique_id = "ares_shutdown";
              default_entity_id = "button.shut_down_gaming_pc";
              icon = "mdi:power";
              command_topic = "hestia/ares/shutdown";
            }
            {
              name = "RGB off";
              unique_id = "ares_rgb_off";
              default_entity_id = "button.rgb_off_gaming_pc";
              icon = "mdi:led-off";
              command_topic = "hestia/ares/rgb-off";
            }
          ];

      # Active 15-minute Finnish electricity prices published by
      # energy-metrics.service so Home Assistant graphs prices and computes
      # Energy dashboard costs without a duplicate upstream fetcher.
      mqtt.sensor =
        map
          (
            sensor:
            sensor
            // {
              state_topic = "hestia/energy/price";
              unit_of_measurement = "EUR/kWh";
              state_class = "measurement";
              suggested_display_precision = 4;
              availability_mode = "all";
              device = {
                identifiers = [ "hestia_energy" ];
                name = "Electricity price";
                model = "FI 15-min spot";
              };
            }
          )
          [
            {
              name = "All-in";
              unique_id = "electricity_all_in_price";
              default_entity_id = "sensor.electricity_all_in_price";
              icon = "mdi:currency-eur";
              value_template = "{{ value_json.all_in_eur_per_kwh if value_json is mapping and value_json.all_in_eur_per_kwh is number else none }}";
              json_attributes_topic = "hestia/energy/price";
              availability = [
                { topic = "hestia/energy/status"; }
                {
                  topic = "hestia/energy/price";
                  value_template = "{{ 'online' if value_json is mapping and value_json.all_in_eur_per_kwh is number else 'offline' }}";
                }
              ];
            }
            {
              name = "Spot";
              unique_id = "electricity_spot_price";
              default_entity_id = "sensor.electricity_spot_price";
              icon = "mdi:flash";
              value_template = "{{ value_json.spot_incl_vat_eur_per_kwh if value_json is mapping and value_json.spot_incl_vat_eur_per_kwh is number else none }}";
              availability = [
                { topic = "hestia/energy/status"; }
                {
                  topic = "hestia/energy/price";
                  value_template = "{{ 'online' if value_json is mapping and value_json.spot_incl_vat_eur_per_kwh is number else 'offline' }}";
                }
              ];
            }
          ]
        # Hestia's ops snapshot from ops-metrics.service, for the Iris dashboard.
        # A source it could not read is null, which makes its sensors unavailable.
        ++
          map
            (
              {
                source,
                field,
                attributes ? false,
                ...
              }@sensor:
              removeAttrs sensor [
                "source"
                "field"
                "attributes"
              ]
              // {
                default_entity_id = "sensor.${sensor.unique_id}";
                state_topic = "hestia/ops/status";
                value_template = "{{ value_json.${source}.${field} if value_json.${source} else none }}";
                # Four missed snapshots, in case the service hangs while connected.
                expire_after = 120;
                availability_mode = "all";
                availability = [
                  { topic = "hestia/ops/availability"; }
                  {
                    topic = "hestia/ops/status";
                    value_template = "{{ 'online' if value_json.${source} else 'offline' }}";
                  }
                ];
                device = {
                  identifiers = [ "hestia_ops" ];
                  name = "Hestia ops";
                  model = "ops-metrics.service";
                };
              }
              // lib.optionalAttrs attributes {
                json_attributes_topic = "hestia/ops/status";
                json_attributes_template = "{{ (value_json.${source} or {}) | tojson }}";
              }
            )
            [
              {
                name = "Agents running";
                unique_id = "hestia_ops_agents_running";
                icon = "mdi:robot";
                source = "t3";
                field = "running";
              }
              {
                name = "Agents waiting";
                unique_id = "hestia_ops_agents_waiting";
                icon = "mdi:account-alert";
                source = "t3";
                field = "needs_you";
                attributes = true;
              }
              {
                name = "Heavy queue";
                unique_id = "hestia_ops_heavy";
                icon = "mdi:tray-full";
                source = "heavy";
                field = "state";
                attributes = true;
              }
              {
                name = "RAM";
                unique_id = "hestia_ops_ram";
                icon = "mdi:memory";
                unit_of_measurement = "%";
                source = "host";
                field = "ram_percent";
              }
              {
                name = "Root disk";
                unique_id = "hestia_ops_disk";
                icon = "mdi:harddisk";
                unit_of_measurement = "%";
                source = "host";
                field = "disk_percent";
              }
              {
                name = "Gatus failing";
                unique_id = "hestia_ops_gatus_failing";
                icon = "mdi:heart-pulse";
                source = "gatus";
                field = "failing";
                attributes = true;
              }
            ];

      # Next bus distance changes every second while a bus is near.
      recorder.exclude = {
        entities = [ "sensor.next_bus_distance" ];
        # Live status only; Prometheus already keeps the host's history.
        entity_globs = [ "sensor.hestia_ops_*" ];
      };

      rest = [
        {
          resource = "https://api.digitransit.fi/routing/v2/hsl/gtfs/v1";
          method = "POST";
          headers = {
            Content-Type = "application/json";
            digitransit-subscription-key = "!secret digitransit_api_key";
          };
          payload = digitransitQuery;
          scan_interval = 15;
          timeout = 10;
          sensor = [
            {
              name = "Pohjantori departures";
              unique_id = "pohjantori_departures";
              icon = "mdi:bus-clock";
              value_template = ''
                {{ value_json.data.stop.stoptimesWithoutPatterns
                   | selectattr('trip.route.shortName', 'in', ['111', '113'])
                   | list | count }}
              '';
              json_attributes_path = "$.data.stop";
              json_attributes = [
                "lat"
                "lon"
                "stoptimesWithoutPatterns"
              ];
            }
          ];
        }
      ];
    };

  };

  # HSL's live vehicle positions, limited to the directions of 111 and 113
  # that serve Pohjantori.
  services.mosquitto.bridges.hsl = {
    addresses = [
      {
        address = "mqtt.hsl.fi";
        port = 8883;
      }
    ];
    topics = [
      "/hfp/v2/journey/ongoing/vp/bus/+/+/2111/1/# in 0"
      "/hfp/v2/journey/ongoing/vp/bus/+/+/2113/2/# in 0"
    ];
    settings = {
      bridge_cafile = "/etc/ssl/certs/ca-certificates.crt";
      # mqtt.hsl.fi rejects MQTT 5 connections.
      bridge_protocol_version = "mqttv311";
      try_private = false;
      cleansession = true;
      notifications = false;
    };
  };

  # Home Assistant resolves !secret values from secrets.yaml next to its
  # generated configuration. The rendered file lives in /run and never in
  # the Nix store; only this symlink is placed in Home Assistant's state dir.
  sops = {
    secrets = {
      digitransit-api-key = { };
      mythos-wifi-qr-payload = {
        owner = "hass";
        group = "hass";
        mode = "0400";
      };
    };
    templates."home-assistant-secrets.yaml" = {
      owner = "hass";
      group = "hass";
      mode = "0400";
      content = ''
        digitransit_api_key: ${config.sops.placeholder.digitransit-api-key}
      '';
    };
  };

  systemd = {
    # Keep configuration.yaml declarative while allowing Home Assistant to
    # manage automations, scenes, and scripts created through the UI.
    tmpfiles.rules =
      let
        configDir = config.services.home-assistant.configDir;
      in
      [
        "f ${configDir}/automations.yaml 0600 hass hass -"
        "f ${configDir}/scenes.yaml 0600 hass hass -"
        "f ${configDir}/scripts.yaml 0600 hass hass -"
        "L+ ${configDir}/secrets.yaml - - - - ${config.sops.templates."home-assistant-secrets.yaml".path}"
      ];

    services = {
      # Restart Home Assistant when the encrypted source changes. This replaces
      # sops-nix's deprecated activation-script restartUnits mechanism.
      home-assistant = {
        restartTriggers = [
          config.sops.secrets.digitransit-api-key.sopsFileHash
          (builtins.toJSON config.services.home-assistant.config)
          (builtins.toJSON config.services.home-assistant.lovelaceConfig)
        ];
        # A reload makes Home Assistant exit and come back through Restart=,
        # which switch-to-configuration reports as a failed unit. Restart on
        # config changes instead.
        reloadTriggers = lib.mkForce [ ];
      };

      # Generate the Wi-Fi QR code from its runtime secret. The QR payload and
      # resulting image never enter the Nix store.
      home-assistant-wifi-qr = {
        description = "Generate the Mythos Wi-Fi QR code";
        wantedBy = [ "multi-user.target" ];
        before = [ "home-assistant.service" ];
        requiredBy = [ "home-assistant.service" ];
        restartTriggers = [ config.sops.secrets.mythos-wifi-qr-payload.sopsFileHash ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "hass";
          Group = "hass";
          UMask = "0077";
        };
        script = ''
          set -euo pipefail
          install -d -m 0700 ${config.services.home-assistant.configDir}/www
          payload="$(< ${config.sops.secrets.mythos-wifi-qr-payload.path})"
          test -n "$payload"
          printf '%s' "$payload" \
            | ${pkgs.qrencode}/bin/qrencode \
                -t PNG -l Q -s 8 -m 2 \
                -o ${config.services.home-assistant.configDir}/www/mythos-wifi.png
        '';
      };
    };
  };

  # Sonos sends push updates back to Home Assistant on TCP 1400.
  networking.firewall.interfaces.enp31s0.allowedTCPPorts = [
    1400
    8123
  ];
}

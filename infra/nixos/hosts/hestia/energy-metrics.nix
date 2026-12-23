{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.hestiaEnergyMetrics;
  configFile = pkgs.writeText "energy-metrics.json" (
    builtins.toJSON {
      listenHost = "127.0.0.1";
      listenPort = cfg.port;
      mqttHost = "127.0.0.1";
      mqttPort = 1883;
      zone = cfg.zone;
      plugs = cfg.plugs;
      tariffs = cfg.tariffs;
    }
  );
in
{
  options.services.hestiaEnergyMetrics = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Export Zigbee wall-plug readings and Finnish 15-minute spot/tariff prices to Alloy.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 9108;
      description = "Loopback HTTP port scraped by Hestia's Alloy.";
    };

    zone = lib.mkOption {
      type = lib.types.str;
      default = "FI";
      description = "Bidding zone label for electricity spot and tariff series.";
    };

    plugs = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            host = lib.mkOption {
              type = lib.types.str;
              description = "Physical host name (must represent whole-machine wall power, never a nested VM).";
            };
            plug = lib.mkOption {
              type = lib.types.str;
              description = "Zigbee2MQTT friendly name for the smart plug.";
            };
            topic = lib.mkOption {
              type = lib.types.str;
              description = "MQTT topic to subscribe to (read-only).";
            };
            staleSeconds = lib.mkOption {
              type = lib.types.int;
              default = 300;
              description = "Omit plug power and energy series after this many seconds without an MQTT update.";
            };
          };
        }
      );
      default = [
        {
          host = "ares";
          plug = "pc_plug";
          topic = "zigbee2mqtt/pc_plug";
          staleSeconds = 300;
        }
      ];
      description = "Read-only Zigbee smart plugs exported to Prometheus.";
    };

    # All variable tariff rates are EUR/kWh excluding VAT; VAT is applied once
    # across (spot + margin + transfer + tax). Leave transferExVatEurPerKwh and
    # retailMarginExVatEurPerKwh null until actual contract/DSO rates are known:
    # energy_price_all_in_eur_per_kwh is omitted whenever any component is null.
    tariffs = lib.mkOption {
      type = lib.types.listOf (
        lib.types.submodule {
          options = {
            effectiveFrom = lib.mkOption {
              type = lib.types.str;
              description = "ISO-8601 timestamp with timezone offset when this tariff entry takes effect.";
            };
            vatRate = lib.mkOption {
              type = lib.types.nullOr lib.types.float;
              default = null;
              description = "Finnish VAT rate as a fraction (e.g. 0.255 for 25.5%).";
            };
            electricityTaxExVatEurPerKwh = lib.mkOption {
              type = lib.types.nullOr lib.types.float;
              default = null;
              description = "Electricity tax + stockpile fee in EUR/kWh excluding VAT.";
            };
            transferExVatEurPerKwh = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.oneOf [
                  lib.types.float
                  (lib.types.attrsOf lib.types.anything)
                ]
              );
              default = null;
              description = "DSO transfer fee in EUR/kWh excluding VAT (flat float or Europe/Helsinki TOU rule object; null when unknown).";
            };
            retailMarginExVatEurPerKwh = lib.mkOption {
              type = lib.types.nullOr lib.types.float;
              default = null;
              description = "Retailer spot margin in EUR/kWh excluding VAT (null when unknown).";
            };
          };
        }
      );
      default = [
        {
          # Finland VAT 25.5% (since 2024-09-01), Class I electricity tax 2.24 + 0.013 c/kWh ex-VAT.
          effectiveFrom = "2024-09-01T00:00:00+03:00";
          vatRate = 0.255;
          electricityTaxExVatEurPerKwh = 0.02253;
          transferExVatEurPerKwh = null;
          retailMarginExVatEurPerKwh = null;
        }
        {
          # Class I stockpile fee increase on 2026-04-01: 2.24 + 0.085 = 2.325 c/kWh ex-VAT
          # (2.917875 c/kWh incl. 25.5% VAT).
          effectiveFrom = "2026-04-01T00:00:00+03:00";
          vatRate = 0.255;
          electricityTaxExVatEurPerKwh = 0.02325;
          transferExVatEurPerKwh = null;
          retailMarginExVatEurPerKwh = null;
        }
        {
          # Flat transfer (2.77 c/kWh incl. 25.5% VAT) and retail margin (0.59 c/kWh incl.
          # 25.5% VAT) alongside the Class I tax.
          effectiveFrom = "2026-10-01T00:00:00+03:00";
          vatRate = 0.255;
          electricityTaxExVatEurPerKwh = 0.02325;
          transferExVatEurPerKwh = 0.0277 / 1.255;
          retailMarginExVatEurPerKwh = 0.0059 / 1.255;
        }
      ];
      description = "Effective-dated Finnish electricity tariff schedule (ex-VAT EUR/kWh).";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.energy-metrics = {
      isSystemUser = true;
      group = "energy-metrics";
    };
    users.groups.energy-metrics = { };

    systemd.services.energy-metrics = {
      description = "Export Zigbee wall-plug and Finnish 15-minute spot/tariff metrics for Alloy";
      wantedBy = [ "multi-user.target" ];
      after = [
        "mosquitto.service"
        "network-online.target"
      ];
      wants = [
        "mosquitto.service"
        "network-online.target"
      ];
      environment = {
        ENERGY_METRICS_CONFIG = "${configFile}";
        TZDIR = "${pkgs.tzdata}/share/zoneinfo";
      };
      serviceConfig = {
        User = "energy-metrics";
        Group = "energy-metrics";
        StateDirectory = "energy-metrics";
        StateDirectoryMode = "0750";
        ExecStart = "${
          pkgs.python3.withPackages (ps: [ ps.paho-mqtt ])
        }/bin/python3 ${./energy-metrics.py}";
        Restart = "always";
        RestartSec = 5;
        MemoryMax = "64M";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
      };
    };
  };
}

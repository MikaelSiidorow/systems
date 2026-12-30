{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  unstablePkgs = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system};
  yaml = pkgs.formats.yaml { };
  irisLovelaceFile = yaml.generate "ui-lovelace-iris.yaml" {
    title = "Iris";
    kiosk_mode.kiosk = true;
    views = [
      {
        title = "Iris";
        path = "iris";
        panel = true;
        cards = [ { type = "custom:iris-dashboard"; } ];
      }
    ];
  };
  dashboardModule =
    pname:
    let
      js = ./. + "/${pname}.js";
      css = ./. + "/${pname}.css";
    in
    pkgs.stdenvNoCC.mkDerivation {
      inherit pname;
      version = builtins.substring 0 12 (
        builtins.hashString "sha256" (builtins.hashFile "sha256" js + builtins.hashFile "sha256" css)
      );
      dontUnpack = true;
      installPhase = ''
        install -Dm0444 ${js} "$out/${pname}.js"
        install -Dm0444 ${css} "$out/${pname}.css"
      '';
      passthru.entrypoint = "${pname}.js";
    };
in
{
  # Keep the Home Assistant configuration and entities in Nix, but implement
  # the information display as an ordinary typed web component. Home Assistant
  # injects live entity state through the component's `hass` property.
  services.home-assistant = {
    customLovelaceModules = lib.mkForce [
      (dashboardModule "mythos-dashboard")
      (dashboardModule "iris-dashboard")
      unstablePkgs.home-assistant-custom-lovelace-modules.kiosk-mode
    ];

    lovelaceConfig = lib.mkForce {
      title = "Information display";
      kiosk_mode.kiosk = true;
      views = [
        {
          title = "Home";
          path = "home";
          panel = true;
          cards = [ { type = "custom:mythos-dashboard"; } ];
        }
        {
          # The OLED phone at iris.home.arpa.
          title = "Iris";
          path = "iris";
          panel = true;
          cards = [ { type = "custom:iris-dashboard"; } ];
        }
        {
          title = "Cast";
          path = "cast";
          visible = false;
          cards = [
            {
              type = "custom:mythos-dashboard";
              cast_view = true;
            }
          ];
        }
      ];
    };

    config = {
      # Dedicated dashboard so Iris can set it as its default device dashboard
      # in Home Assistant Profile instead of landing on Mythos.
      lovelace.dashboards.iris-display = {
        mode = "yaml";
        filename = "ui-lovelace-iris.yaml";
        title = "Iris";
        icon = "mdi:tablet-dashboard";
        show_in_sidebar = true;
        require_admin = false;
      };

      script.show_information_display_on_tv = {
        alias = "Show information display on TV";
        icon = "mdi:cast-connected";
        # A press during the weekday wake must not cancel the automation waiting on it.
        mode = "single";
        sequence = [
          {
            "if" = [
              {
                condition = "state";
                entity_id = "media_player.living_room_tv";
                state = [
                  "off"
                  "standby"
                ];
              }
            ];
            "then" = [
              {
                action = "media_player.turn_on";
                target.entity_id = "media_player.living_room_tv";
                continue_on_error = true;
              }
              { delay.seconds = 5; }
            ];
          }
          {
            action = "cast.show_lovelace_view";
            data = {
              entity_id = "media_player.living_room_tv";
              dashboard_path = "information-display";
              view_path = "cast";
            };
          }
        ];
      };

      input_button.show_information_display_on_tv = {
        name = "Show information display on TV";
        icon = "mdi:cast-connected";
      };

      input_boolean.information_display_morning_active = {
        name = "Morning information display active";
        icon = "mdi:television-dashboard";
      };

      input_boolean.guest_wifi_qr = {
        name = "Show guest Wi-Fi QR";
        icon = "mdi:qrcode";
        initial = false;
      };

      "automation information_display" = [
        {
          # Only admins may call cast.show_lovelace_view, and Iris signs in as a
          # restricted user. An automation runs without the caller's user.
          id = "information_display_show_on_tv";
          alias = "Information display · show on TV";
          mode = "single";
          triggers = [
            {
              trigger = "button.pressed";
              target.entity_id = "input_button.show_information_display_on_tv";
            }
          ];
          actions = [ { action = "script.show_information_display_on_tv"; } ];
        }
        {
          id = "information_display_weekday_start";
          alias = "Information display · weekday start";
          mode = "single";
          triggers = [
            {
              trigger = "time";
              at = "07:00:00";
            }
          ];
          conditions = [
            {
              condition = "time";
              weekday = [
                "mon"
                "tue"
                "wed"
                "thu"
                "fri"
              ];
            }
          ];
          actions = [
            { action = "script.show_information_display_on_tv"; }
            {
              action = "input_boolean.turn_on";
              target.entity_id = "input_boolean.information_display_morning_active";
            }
          ];
        }
        {
          id = "information_display_weekday_stop";
          alias = "Information display · weekday stop";
          mode = "single";
          triggers = [
            {
              trigger = "time";
              at = "09:00:00";
            }
          ];
          conditions = [
            {
              condition = "time";
              weekday = [
                "mon"
                "tue"
                "wed"
                "thu"
                "fri"
              ];
            }
            {
              condition = "state";
              entity_id = "input_boolean.information_display_morning_active";
              state = "on";
            }
          ];
          actions = [
            {
              action = "media_player.turn_off";
              target.entity_id = "media_player.living_room_tv";
              continue_on_error = true;
            }
            {
              action = "input_boolean.turn_off";
              target.entity_id = "input_boolean.information_display_morning_active";
            }
          ];
        }
        {
          id = "information_display_guest_wifi_timeout";
          alias = "Information display · hide guest Wi-Fi QR";
          mode = "restart";
          triggers = [
            {
              trigger = "state";
              entity_id = "input_boolean.guest_wifi_qr";
              to = "on";
            }
          ];
          actions = [
            { delay.minutes = 30; }
            {
              action = "input_boolean.turn_off";
              target.entity_id = "input_boolean.guest_wifi_qr";
            }
          ];
        }
      ];
    };
  };

  systemd.tmpfiles.rules = [
    "L+ ${config.services.home-assistant.configDir}/ui-lovelace-iris.yaml - - - - ${irisLovelaceFile}"
  ];

  systemd.services.home-assistant.restartTriggers = [ irisLovelaceFile ];
}

{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  favorites = import ./favorites.nix;
  windowClasses = {
    "t3code.desktop" = "com.t3tools.T3Code";
  };
  focusOrLaunch = pkgs.writeShellScript "focus-or-launch" ''
    window=$(${pkgs.kdotool}/bin/kdotool search --limit 1 --class "^$1$") || exit 1
    if [ -n "$window" ]; then
      exec ${pkgs.kdotool}/bin/kdotool windowactivate "$window"
    fi
    exec ${pkgs.gtk3}/bin/gtk-launch "$2"
  '';
in
{
  # Let GDM remember the last login instead of forcing Plasma at every boot.
  services.desktopManager.plasma6.enable = true;
  services.displayManager.defaultSession = null;
  programs.kde-pim.enable = false;
  environment.plasma6.excludePackages = with pkgs.kdePackages; [
    elisa
    krdp
  ];

  home-manager.users.mikaelsiidorow = {
    imports = [ inputs.plasma-manager.homeModules.plasma-manager ];

    # Run plasma-manager's normal login scripts in the active desktop session.
    # Without a running Plasma shell the next login picks up the new layout.
    xdg.dataFile."plasma-manager/data/desktop_script_panels.js".onChange = ''
      if ${pkgs.systemd}/bin/systemctl --user is-active --quiet plasma-plasmashell.service; then
        run ${pkgs.systemd}/bin/systemd-run --user --wait --collect --quiet \
          "$HOME/.local/share/plasma-manager/run_all.sh"
      fi
    '';

    programs.plasma = {
      enable = true;
      session.sessionRestore.restoreOpenApplicationsOnLogin = "startWithEmptySession";
      configFile = {
        baloofilerc."Basic Settings"."Indexing-Enabled" = false;
        # Leave Secret Service to GNOME Keyring. KDE apps can still use KWallet.
        kwalletrc."org.freedesktop.secrets".apiEnabled = false;
        kdeglobals.KDE.AnimationDurationFactor = 0.25;
        plasmanotifyrc.DoNotDisturb.WhenScreenSharing = true;
        klipperrc.General = {
          MaxClipItems = 50;
          KeepClipboardContents = false;
          SaveImages = true;
          SaveSelection = false;
          NoEmptyClipboard = false;
        };
        knighttimerc = {
          General.Source = "Location";
          Location = {
            Automatic = false;
            Latitude = 60.1699;
            Longitude = 24.9384;
          };
        };
      };
      input.keyboard.layouts = [
        {
          layout = "fi";
          variant = "nodeadkeys";
        }
      ];
      input.touchpads = [
        {
          name = "PIXA3854:00 093A:1343 Touchpad";
          vendorId = "093A";
          productId = "1343";
          disableWhileTyping = false;
          naturalScroll = true;
        }
      ];

      panels = [
        {
          location = "top";
          height = 32;
          floating = true;
          widgets = [
            "org.kde.plasma.panelspacer"
            {
              digitalClock = {
                date = {
                  enable = true;
                  format.custom = "ddd d MMM";
                  position = "besideTime";
                };
                time.format = "24h";
              };
            }
            "org.kde.plasma.panelspacer"
            # Plasma scripting cannot configure widgets nested inside the tray.
            {
              systemTray.items.hidden = [
                "org.kde.plasma.battery"
                "steam"
                "vesktop_status_icon_1"
                "org.kde.plasma.clipboard"
                "org.kde.plasma.brightness"
                "org.kde.plasma.mediacontroller"
              ];
            }
            { battery.showPercentage = true; }
          ];
        }
      ];
      # Keep the existing desktop config and skip the layout script in GNOME.
      startup.desktopScript.panels.preCommands = lib.mkForce ''
        [ "$XDG_CURRENT_DESKTOP" = KDE ] || exit 0
      '';

      shortcuts.kwin = {
        Overview = [
          "Meta"
          "Meta+W"
        ];
        "Edit Tiles" = [ ];
        "Walk Through Windows of Current Application" = [
          "Alt+§"
          "Alt+`"
          "Meta+`"
        ];
      };
      shortcuts."services/com.mitchellh.ghostty.desktop".new-window = "Meta+T";
      shortcuts.plasmashell = {
        "activate application launcher" = "Alt+F1";
      }
      // builtins.listToAttrs (
        lib.imap1 (i: _: lib.nameValuePair "activate task manager entry ${toString i}" [ ]) favorites
      );
      hotkeys.commands = {
        vicinae = {
          key = "Meta+Space";
          command = "${pkgs.vicinae}/bin/vicinae toggle";
        };
      }
      // builtins.listToAttrs (
        lib.imap1 (
          i: app:
          let
            class = windowClasses.${app} or (lib.removeSuffix ".desktop" app);
          in
          lib.nameValuePair "favorite-${toString i}" {
            name = "Focus or launch ${app}";
            key = "Meta+${toString i}";
            command = "${focusOrLaunch} ${class} ${app}";
          }
        ) favorites
      );
    };
  };

  systemd.user.services.framework-plasma = {
    description = "Apply Framework Plasma desktop settings";
    wantedBy = [ "plasma-workspace.target" ];
    after = [ "plasma-plasmashell.service" ];
    unitConfig.ConditionUser = "mikaelsiidorow";
    serviceConfig.Type = "oneshot";
    path = with pkgs; [
      glib
      jq
      kdePackages.kconfig
      kdePackages.libkscreen
      kdePackages.plasma-workspace
    ];
    script = ''
      kwriteconfig6 --file kdeglobals --group General --key AccentColor --notify 184,117,220
      plasma-apply-colorscheme BreezeDark
      plasma-apply-colorscheme -a '#b875dc'

      # KScreen reports Automatic as vrrPolicy 2.
      if kscreen-doctor -j | jq -e '
        .outputs[] | select(.name == "eDP-1" and .enabled and (.scale != 1.5 or .vrrPolicy != 2))
      ' >/dev/null; then
        kscreen-doctor output.eDP-1.scale.1.5 output.eDP-1.vrrpolicy.automatic
      fi

      gdbus call --session --dest org.kde.plasmashell --object-path /PlasmaShell \
        --method org.kde.PlasmaShell.evaluateScript '
          for (const desktop of desktops()) {
            desktop.wallpaperPlugin = "org.kde.image";
            desktop.currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
            desktop.writeConfig("Image", "file:///run/current-system/sw/share/backgrounds/gnome/blobs-d.svg");
          }
        '
    '';
  };
}

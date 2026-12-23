{ lib, pkgs, ... }:
let
  vicinae = pkgs.gnomeExtensions.vicinae;
  noBindings = lib.gvariant.mkEmptyArray lib.gvariant.type.string;
  mediaKeys = "org/gnome/settings-daemon/plugins/media-keys";
  screenshotShortcut = "${mediaKeys}/custom-keybindings/flameshot";
  terminalShortcut = "${mediaKeys}/custom-keybindings/ghostty";
  clipboardShortcut = "${mediaKeys}/custom-keybindings/clipboard";
  launcherShortcut = "${mediaKeys}/custom-keybindings/vicinae";
in
{
  services = {
    displayManager.gdm.enable = true;
    desktopManager.gnome.enable = true;
    pipewire = {
      enable = true;
      pulse.enable = true;
      alsa.enable = true;
    };
  };

  environment.sessionVariables = {
    # Shorten the lock screen message delay after a quick fingerprint match.
    GDM_MESSAGE_TIME_MULTIPLIER = "0.25";
    # Keep Shell transitions at a quarter of their usual duration.
    GNOME_SHELL_SLOWDOWN_FACTOR = "0.25";
  };

  # GNOME keeps per-user overrides and docked layouts in ~/.config/monitors.xml.
  environment.etc."xdg/monitors.xml".source = ./monitors.xml;

  environment.gnome.excludePackages = [
    pkgs.epiphany
    pkgs.gnome-connections
    pkgs.gnome-maps
    pkgs.gnome-tour
    pkgs.gnome-weather
    pkgs.simple-scan
  ];

  # Files calls GNOME Console directly. Prefer Ghostty for XDG terminal launches.
  environment.systemPackages = [
    pkgs.ghostty
    pkgs.flameshot
    vicinae
  ];
  xdg.terminal-exec = {
    enable = true;
    settings.default = [ "com.mitchellh.ghostty.desktop" ];
  };

  home-manager.users.mikaelsiidorow.xdg.configFile."ghostty/config.ghostty".text = ''
    theme = Carbonfox
  '';

  home-manager.users.mikaelsiidorow.programs.vicinae = {
    enable = true;
    systemd.enable = true;
    enableFirefoxIntegration = false;
    mutableSettings = true;
    settings = {
      # Vicinae can detect light mode even when GNOME prefers dark.
      theme.dark.name = "catppuccin-mocha";
      theme.light.name = "catppuccin-mocha";
      providers.clipboard.preferences = {
        ignorePasswords = true;
        evictionThreshold = "3600";
      };
      telemetry.system_info = false;
      input_server.enabled = false;
      tray.enabled = false;
    };
  };

  home-manager.users.mikaelsiidorow.dconf.settings = {
    "org/gnome/desktop/background" = {
      picture-uri = "file:///run/current-system/sw/share/backgrounds/gnome/blobs-l.svg";
      picture-uri-dark = "file:///run/current-system/sw/share/backgrounds/gnome/blobs-d.svg";
    };
    "org/gnome/desktop/interface" = {
      color-scheme = "prefer-dark";
      accent-color = "purple";
      show-battery-percentage = true;
      clock-show-weekday = true;
      enable-hot-corners = false;
    };
    "org/gnome/desktop/notifications".show-in-lock-screen = false;
    "org/gnome/desktop/peripherals/mouse" = {
      speed = 0.25;
      accel-profile = "flat";
    };
    "org/gnome/desktop/peripherals/touchpad" = {
      speed = 0.25;
      accel-profile = "adaptive";
      disable-while-typing-timeout = lib.gvariant.mkUint32 300;
    };
    "org/gnome/settings-daemon/plugins/power".ambient-enabled = false;
    # GNOME binds Super+number to favorites in order.
    "org/gnome/shell".favorite-apps = [
      "t3code.desktop"
      "firefox.desktop"
      "com.mitchellh.ghostty.desktop"
      "vesktop.desktop"
    ];
    "org/gnome/shell".enabled-extensions = [ vicinae.extensionUuid ];
    "org/gnome/shell/extensions/vicinae" = {
      enable-clipboard-monitoring = true;
      show-status-indicator = false;
    };
    # Free Super+Space for the launcher, keeping the keyboard layout key.
    "org/gnome/desktop/wm/keybindings".switch-input-source = [ "XF86Keyboard" ];
    "org/gnome/shell/keybindings" = {
      show-screenshot-ui = noBindings;
      toggle-message-tray = [ "<Super>m" ];
    };
    ${mediaKeys}.custom-keybindings = [
      "/${terminalShortcut}/"
      "/${screenshotShortcut}/"
      "/${launcherShortcut}/"
      "/${clipboardShortcut}/"
    ];
    ${launcherShortcut} = {
      name = "Vicinae";
      command = "${pkgs.vicinae}/bin/vicinae toggle";
      binding = "<Super>space";
    };
    ${clipboardShortcut} = {
      name = "Vicinae clipboard history";
      command = "${pkgs.vicinae}/bin/vicinae deeplink vicinae://launch/clipboard/history";
      binding = "<Super>v";
    };
    ${screenshotShortcut} = {
      name = "Flameshot";
      command = "flameshot gui";
      binding = "Print";
    };
    ${terminalShortcut} = {
      name = "Ghostty";
      command = "ghostty";
      binding = "<Super>t";
    };
  };

  xdg.mime.defaultApplications = {
    "x-scheme-handler/http" = "firefox.desktop";
    "x-scheme-handler/https" = "firefox.desktop";
    "text/html" = "firefox.desktop";
    "application/xhtml+xml" = "firefox.desktop";
  };
}

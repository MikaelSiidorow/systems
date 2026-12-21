{ lib, pkgs, ... }:
let
  mediaKeys = "org/gnome/settings-daemon/plugins/media-keys";
  screenshotShortcut = "${mediaKeys}/custom-keybindings/flameshot";
  terminalShortcut = "${mediaKeys}/custom-keybindings/ghostty";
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

  # Files calls GNOME Console directly. Prefer Ghostty for XDG terminal launches.
  environment.systemPackages = [
    pkgs.ghostty
    pkgs.flameshot
  ];
  xdg.terminal-exec = {
    enable = true;
    settings.default = [ "com.mitchellh.ghostty.desktop" ];
  };

  fonts.packages = [
    pkgs.inter
    pkgs.jetbrains-mono
  ];

  home-manager.users.mikaelsiidorow.xdg.configFile."ghostty/config.ghostty".text = ''
    font-family = JetBrains Mono
    theme = Carbonfox
  '';

  home-manager.users.mikaelsiidorow.dconf.settings = {
    "org/gnome/desktop/background" = {
      picture-uri = "";
      picture-uri-dark = "";
      primary-color = "#20282a";
      secondary-color = "#161616";
      color-shading-type = "vertical";
    };
    "org/gnome/desktop/interface" = {
      color-scheme = "prefer-dark";
      accent-color = "teal";
      font-name = "Inter 11";
      monospace-font-name = "JetBrains Mono 11";
      show-battery-percentage = true;
    };
    "org/gnome/settings-daemon/plugins/power".ambient-enabled = false;
    # GNOME binds Super+number to favorites in order.
    "org/gnome/shell".favorite-apps = [
      "t3code.desktop"
      "firefox.desktop"
      "com.mitchellh.ghostty.desktop"
      "org.gnome.Nautilus.desktop"
      "org.gnome.TextEditor.desktop"
      "org.gnome.Settings.desktop"
    ];
    "org/gnome/shell/keybindings".show-screenshot-ui =
      lib.gvariant.mkEmptyArray lib.gvariant.type.string;
    ${mediaKeys}.custom-keybindings = [
      "/${terminalShortcut}/"
      "/${screenshotShortcut}/"
    ];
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

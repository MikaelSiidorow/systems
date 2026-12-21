{ pkgs, ... }:
let
  mediaKeys = "org/gnome/settings-daemon/plugins/media-keys";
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
  environment.systemPackages = [ pkgs.ghostty ];
  xdg.terminal-exec = {
    enable = true;
    settings.default = [ "com.mitchellh.ghostty.desktop" ];
  };

  home-manager.users.mikaelsiidorow.dconf.settings = {
    "org/gnome/desktop/interface".color-scheme = "prefer-dark";
    "org/gnome/settings-daemon/plugins/power".ambient-enabled = false;
    ${mediaKeys}.custom-keybindings = [ "/${terminalShortcut}/" ];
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

# Linux-specific desktop applications
{
  pkgs,
  pkgs-unstable,
  ...
}:
{
  home.packages = with pkgs; [
    # Communication
    pkgs-unstable.thunderbird
    pkgs-unstable.vesktop
    # telegram-desktop - using flatpak instead due to graphics driver issues

    # Password manager
    bitwarden-desktop

    # Game development
    pkgs-unstable.godot_4 # `godot4` on PATH for headless / scripting use

    # Productivity
    obsidian

    # Cloud
    stripe-cli

    # Screenshot
    flameshot

    # Terminal
    ghostty
  ];
}

{ pkgs, username, ... }:
{
  # NixOS inside WSL2 on ares, the Windows gaming PC. Hestia builds the image
  # and imports it on ares; see README.md.
  wsl = {
    enable = true;
    defaultUser = username;
  };

  networking.hostName = "ares-wsl";

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  environment.systemPackages = with pkgs; [
    git
    htop
  ];

  system.stateVersion = "26.05";
}

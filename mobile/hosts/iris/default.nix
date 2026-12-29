# Iris — OnePlus Nord 4 (CPH2663 / avalon) running LineageOS 24 + Nix-on-Droid.
{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  homeDir = "/data/data/com.termux.nix/files/home";

  sshdConfig = pkgs.writeText "iris-sshd_config" ''
    Port 8022
    HostKey ${homeDir}/.ssh/ssh_host_ed25519_key
    PidFile ${homeDir}/.ssh/sshd.pid
    AuthorizedKeysFile ${homeDir}/.ssh/authorized_keys
    PasswordAuthentication no
    KbdInteractiveAuthentication no
    PubkeyAuthentication yes
    StrictModes no
    UsePAM no
    Subsystem sftp ${pkgs.openssh}/libexec/sftp-server
  '';

  sshdStart = pkgs.writeShellScriptBin "sshd-start" ''
    set -euo pipefail
    ssh_dir="${homeDir}/.ssh"
    pidfile="$ssh_dir/sshd.pid"
    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"
    if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
      exit 0
    fi
    if [ ! -f "$ssh_dir/ssh_host_ed25519_key" ]; then
      ${pkgs.openssh}/bin/ssh-keygen -t ed25519 -N "" -f "$ssh_dir/ssh_host_ed25519_key" >/dev/null
    fi
    ${pkgs.openssh}/bin/sshd -f ${sshdConfig}
  '';

  authorizedKeys = lib.concatStringsSep "\n" [
    (import ../../../infra/nixos/hosts/framework-key.nix)
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBHSw1Hq0dCnEC2j78BqNKzP+hrn+MLppWELfHgVNCaG"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKO0blqBRE0gg6hBYrsV3a9g5jvfIMWdPkhOkvSjawNH ares"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII+yVViVlIZUmZkOF1k6MYPlfdsTFhl6QnZdYdEmnK9F hestia->iris"
  ];
in
{
  environment.packages = with pkgs; [
    curl
    diffutils
    findutils
    git
    gnugrep
    gnused
    gnutar
    gzip
    openssh
    procps
    sshdStart
    tmux
    tzdata
    unzip
    vim
    which
  ];

  environment.etcBackupExtension = ".bak";
  system.stateVersion = "24.05";
  time.timeZone = "Europe/Helsinki";
  user.shell = "${pkgs.zsh}/bin/zsh";

  # Workaround for nix-community/nix-on-droid#553: Nix 2.35 broke path
  # resolution under Android PRoot (`manifest.nix does not exist`).
  nix.package = pkgs.nixVersions.nix_2_34;

  nix.extraOptions = ''
    experimental-features = nix-command flakes
  '';

  home-manager = {
    useGlobalPkgs = true;
    backupFileExtension = "hm-bak";
    extraSpecialArgs = {
      inherit inputs;
      isDarwin = false;
    };
    config = {
      imports = [ ../../../modules/home/core ];

      home.stateVersion = "26.05";

      home.file.".ssh/authorized_keys".text = authorizedKeys + "\n";

      programs.tmux = {
        enable = true;
        clock24 = true;
        historyLimit = 50000;
        mouse = true;
        terminal = "tmux-256color";
      };

      # Start sshd on port 8022 automatically when a Nix-on-Droid shell opens.
      programs.zsh.initContent = lib.mkAfter ''
        sshd-start 2>/dev/null || true
      '';
    };
  };
}

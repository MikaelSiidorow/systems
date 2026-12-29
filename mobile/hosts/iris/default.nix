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
    if ${pkgs.openssh}/bin/ssh-keyscan -T 2 -p 8022 127.0.0.1 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q 'ssh-'; then
      exit 0
    fi
    if [ -f "$pidfile" ]; then
      pid="$(cat "$pidfile" 2>/dev/null || true)"
      if [ -n "$pid" ] && [ "$(cat "/proc/$pid/comm" 2>/dev/null || true)" = "sshd" ]; then
        kill -9 "$pid" 2>/dev/null || true
        sleep 0.2
      fi
      rm -f "$pidfile"
    fi
    if [ ! -s "$ssh_dir/ssh_host_ed25519_key" ]; then
      rm -f "$ssh_dir/ssh_host_ed25519_key" "$ssh_dir/ssh_host_ed25519_key.pub"
      tmp_key="$(mktemp "$ssh_dir/.host_key.XXXXXX")"
      rm -f "$tmp_key"
      ${pkgs.openssh}/bin/ssh-keygen -t ed25519 -N "" -f "$tmp_key" >/dev/null
      mv "$tmp_key" "$ssh_dir/ssh_host_ed25519_key"
      mv "$tmp_key.pub" "$ssh_dir/ssh_host_ed25519_key.pub"
    fi
    ${pkgs.openssh}/bin/sshd -f ${sshdConfig}
  '';

  authorizedKeys = lib.concatStringsSep "\n" [
    (import ../../../infra/nixos/hosts/framework-key.nix)
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBHSw1Hq0dCnEC2j78BqNKzP+hrn+MLppWELfHgVNCaG"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKO0blqBRE0gg6hBYrsV3a9g5jvfIMWdPkhOkvSjawNH ares"
    ''from="192.168.67.170" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII+yVViVlIZUmZkOF1k6MYPlfdsTFhl6QnZdYdEmnK9F hestia->iris''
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
        sshd-start || true
      '';
    };
  };
}

{
  config,
  pkgs,
  username,
  ...
}:
let
  # Switching from a T3 terminal kills nixos-rebuild when it stops t3code,
  # which leaves t3code down. Build as the user (the root-run flake eval rejects
  # the user-owned checkout), then activate in a separate root unit.
  hestiaSwitch = pkgs.writeShellApplication {
    name = "hestia-switch";
    text = ''
      if [ $# -eq 0 ]; then
        git -C /etc/nixos-repo pull --ff-only
      fi
      flake=''${1:-/etc/nixos-repo/infra}
      system=$(nix build --no-link --print-out-paths "$flake#nixosConfigurations.hestia.config.system.build.toplevel")
      start=$(date +%s)
      sudo systemctl reset-failed hestia-switch 2>/dev/null || true
      sudo systemd-run --unit=hestia-switch --quiet sh -c \
        "${config.nix.package}/bin/nix-env -p /nix/var/nix/profiles/system --set $system && $system/bin/switch-to-configuration switch"
      echo "Switching to $system; if T3 disconnects, check: journalctl -u hestia-switch"
      journalctl -fu hestia-switch --since "@$start" -o cat &
      trap 'kill $! 2>/dev/null || true' EXIT
      while systemctl is-active -q hestia-switch; do sleep 1; done
      sleep 1
      journalctl -u hestia-switch --since "@$start" -o cat | grep "finished switching" >/dev/null
    '';
  };
in
{
  imports = [
    ./ares-port.nix
    ./backups.nix
    ./cli-proxy-api.nix
    ./dev.nix
    ./gpu.nix
    ./t3code.nix
    ./home.nix
    ./home-assistant.nix
    ./monitoring.nix
    ./reverse-proxy.nix
    ./saha.nix
    ./zigbee.nix
  ];

  boot = {
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
    };
    supportedFilesystems = [ "ntfs" ];
    # zenstates (disable-c6 and stock-pstates below) writes CPU MSRs.
    kernelModules = [ "msr" ];
    # Caddy binds the tailnet address, which can appear after Caddy starts.
    kernel.sysctl."net.ipv4.ip_nonlocal_bind" = 1;
  };

  networking = {
    hostName = "hestia";
    networkmanager.enable = false;
  };

  time.timeZone = "Europe/Helsinki";

  # Hestia has hard-frozen without logs; the sp5100_tco watchdog reboots it.
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  # Zen+ can freeze in C6; an alternative to the BIOS "Typical Current Idle".
  systemd.services.disable-c6 = {
    description = "Disable Ryzen C6 state";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.zenstates}/bin/zenstates --c6-disable";
    };
  };

  # The BIOS overclocks P0/P1 to 3.8 GHz all-core at 1.2 V, which hard-freezes
  # under sustained load. Restore stock 3.4 GHz until the BIOS is fixed.
  systemd.services.stock-pstates = {
    description = "Set Ryzen P0/P1 to stock 3.4 GHz";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = [
        "${pkgs.zenstates}/bin/zenstates -p 0 -f 88 -d 8 -v 38"
        "${pkgs.zenstates}/bin/zenstates -p 1 -f 88 -d 8 -v 38"
      ];
    };
  };

  # Hestia builds and deploys the flake-pinned router configurations.
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # llm-agents packages (Codex is a heavy Rust build) are only cached here.
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
    # The defaults (12 jobs x all cores) likely froze Hestia during a remote deploy build.
    max-jobs = 2;
    cores = 6;
    # Agent builds filled the disk; collect garbage mid-build below 10G free, up to 50G.
    min-free = 10 * 1024 * 1024 * 1024;
    max-free = 50 * 1024 * 1024 * 1024;
  };
  services.journald.extraConfig = "SystemMaxUse=1G";
  # Two weeks of generations stay for rollback. A weekly optimise also
  # dedupes the existing store, which auto-optimise-store would not.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    randomizedDelaySec = "1h";
    options = "--delete-older-than 14d";
  };
  nix.optimise = {
    automatic = true;
    dates = [ "weekly" ];
  };

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      # PermitRootLogin already refuses passwords; this stops offering them.
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  # Dewclaw invokes the ordinary OpenSSH client when deploying the routers.
  # Select Hestia's dedicated keys explicitly because they intentionally do
  # not use default personal-key filenames.
  programs.ssh.extraConfig = ''
    Host github.com
      User git
      IdentityFile ${config.sops.secrets.github-ssh-key.path}
      IdentitiesOnly yes

    Host device 192.168.67.1 192.168.67.2
      IdentityFile ${config.sops.secrets.router-deploy-ssh-key.path}
      IdentitiesOnly yes

    # Agents run Windows-only game builds on the gaming PC. Its OpenSSH lacks
    # post-quantum key exchange; the session already runs inside Tailscale.
    Host ares
      User User
      IdentityFile /home/${username}/.ssh/id_ed25519_ares
      IdentitiesOnly yes
      WarnWeakCrypto no
  '';

  # Pin GitHub's published Ed25519 host key so unattended Git operations do
  # not depend on an interactive first-connection prompt.
  programs.ssh.knownHosts."github.com" = {
    hostNames = [ "github.com" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
  };

  programs.git = {
    enable = true;
    config.user = {
      name = "Mikael Siidorow";
      email = "mikael@siidorow.com";
    };
  };

  sops.secrets.github-ssh-key = {
    owner = username;
    group = "users";
    mode = "0400";
  };

  sops.secrets.router-deploy-ssh-key = {
    owner = username;
    group = "users";
    mode = "0600";
  };

  # Join Hestia to the existing Headscale tailnet once with `tailscale up`.
  # The persisted node state keeps that enrollment, while NixOS owns the
  # forwarding and route-advertisement settings needed to reach the home LAN.
  services.tailscale = {
    enable = true;
    openFirewall = true;
    useRoutingFeatures = "server";
    extraSetFlags = [ "--advertise-routes=192.168.67.0/24" ];
  };

  # Tailscale subnet routers benefit from forwarding UDP GRO on the physical
  # interface. Apply the upstream-recommended flags on every boot.
  systemd.services.tailscale-udp-gro-forwarding = {
    description = "Optimize UDP GRO forwarding for Tailscale";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    before = [ "tailscaled.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.ethtool}/bin/ethtool -K enp31s0 rx-udp-gro-forwarding on rx-gro-list off";
    };
  };

  users.users.${username} = {
    isNormalUser = true;
    description = "Mikael Siidorow";
    linger = true;
    extraGroups = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBHSw1Hq0dCnEC2j78BqNKzP+hrn+MLppWELfHgVNCaG"
      # ares, the Windows gaming PC.
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKO0blqBRE0gg6hBYrsV3a9g5jvfIMWdPkhOkvSjawNH ares"
      # tpad's transcript copy (workstations/hosts/tpad/transcripts.nix): it can
      # only write into the archive: no reads, deletes or live symlinks.
      ''restrict,command="${pkgs.rrsync}/bin/rrsync -wo -no-del -munge /home/${username}/agent-transcripts/tpad" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKxJwbkpPlnIWTloYuXjRxezUGMeZWdsuxRT0Hf0E1Iu tpad transcript archive''
    ];
  };

  systemd.tmpfiles.rules = [
    "d /home/${username}/agent-transcripts 0700 ${username} users -"
    "d /home/${username}/agent-transcripts/tpad 0700 ${username} users -"
  ];

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBHSw1Hq0dCnEC2j78BqNKzP+hrn+MLppWELfHgVNCaG"
  ];

  environment.systemPackages = with pkgs; [
    hestiaSwitch
    ddrescue
    ntfs3g
    rsync
    smartmontools
    vim
  ];

  zramSwap = {
    enable = true;
    memoryPercent = 25;
  };

  # This is the release used for the initial installation. Do not change it.
  system.stateVersion = "26.05";
}

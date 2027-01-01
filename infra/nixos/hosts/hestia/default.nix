{
  config,
  pkgs,
  username,
  ...
}:
let
  # Stage both identities alongside SSH. sops-nix requires its keyFile to
  # exist at activation, before these units run on the first switch.
  ageKey = user: directory: {
    description = "Generate the ${directory} age identity";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionPathExists = "!/var/lib/${directory}/key.txt";
    serviceConfig = {
      Type = "oneshot";
      User = user;
      StateDirectory = directory;
      StateDirectoryMode = "0700";
      UMask = "0077";
      # age-keygen creates a 0600 file and refuses to overwrite it.
      ExecStart = "${pkgs.age}/bin/age-keygen -pq -o /var/lib/${directory}/key.txt";
    };
  };

  # Switching from a T3 terminal kills nixos-rebuild when it stops t3code,
  # which leaves t3code down. Build as the user (the root-run flake eval rejects
  # the user-owned checkout), then activate in a separate root unit.
  hestiaSwitch = pkgs.writeShellApplication {
    name = "hestia-switch";
    runtimeInputs = [ pkgs.util-linux ];
    text = ''
      if [ $# -eq 0 ]; then
        # The prebuild fetches the same checkout; take turns.
        flock /etc/nixos-repo/.git/hestia-fetch.lock git -C /etc/nixos-repo pull --ff-only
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
    ../ares-t3.nix
    ./ares-port.nix
    ./backups.nix
    ./cli-proxy-api.nix
    ./cli-proxy-api-catalog.nix
    ./dev.nix
    ./gpu.nix
    ./t3code.nix
    ./katalystd.nix
    ./home.nix
    ./phobos-t3.nix
    ./home-assistant.nix
    ./energy-metrics.nix
    ./monitoring.nix
    ./openwrt-metrics.nix
    ./ops-metrics.nix
    ./reverse-proxy.nix
    ./saha.nix
    ./saha-service.nix
    ./zigbee.nix
  ];

  boot = {
    initrd = {
      availableKernelModules = [ "uas" ];
      # TODO(post-swap): Remove passwordless emergency access after verifying the first Samsung boot.
      systemd.emergencyAccess = true;
    };
    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
    };
    supportedFilesystems = [ "ntfs" ];
    # zenstates (disable-c6 below) writes CPU MSRs.
    kernelModules = [ "msr" ];
    kernel.sysctl = {
      # Caddy binds the tailnet address, which can appear after Caddy starts.
      "net.ipv4.ip_nonlocal_bind" = 1;
      # Reboot automatically on kernel oops/panic instead of hanging headless.
      "kernel.panic" = 10;
      "kernel.panic_on_oops" = 1;
    };
  };

  networking = {
    hostName = "hestia";
    networkmanager.enable = false;
  };

  time.timeZone = "Europe/Helsinki";

  # Hestia has hard-frozen without logs; the sp5100_tco watchdog reboots it
  # on runtime hangs or a stuck final reboot phase.
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "2min";
  };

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

  # Reuse the system-wide SSH jump through ares and the phobos deploy key.
  # One job can use all 16 CPUs and shares WSL's 24 GiB with dev stacks.
  nix.distributedBuilds = true;
  nix.buildMachines = [
    {
      hostName = "phobos";
      sshUser = "root";
      protocol = "ssh-ng";
      systems = [
        "x86_64-linux"
        "i686-linux"
        "x86_64-v1-linux"
        "x86_64-v2-linux"
        "x86_64-v3-linux"
      ];
      maxJobs = 1;
      supportedFeatures = [
        "benchmark"
        "big-parallel"
        "kvm"
        "nixos-test"
      ];
    }
  ];
  nix.settings = {
    builders-use-substitutes = true;
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # llm-agents packages (Codex is a heavy Rust build) are only cached here.
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
    # Default to one local slot until the first successful probe.
    max-jobs = 1;
    cores = 6;
    # Leave room for services during builds. Nix can only reclaim unreferenced paths.
    min-free = 40 * 1024 * 1024 * 1024;
    max-free = 80 * 1024 * 1024 * 1024;
  };
  # Nix clients read max-jobs at startup. With zero local slots they wait
  # for a busy phobos. Keep the optional include writable only by root.
  nix.extraOptions = "!include /run/nix-phobos.conf";
  systemd.services.nix-phobos = {
    description = "Check whether Phobos can take Nix builds";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.openssh ];
    serviceConfig.Type = "oneshot";
    script = ''
      if timeout 12 ${config.nix.package}/bin/nix store info --store ssh-ng://root@phobos >/dev/null 2>&1; then
        echo 'max-jobs = 0' > /run/nix-phobos.conf.tmp
        mv /run/nix-phobos.conf.tmp /run/nix-phobos.conf
      else
        rm -f /run/nix-phobos.conf
      fi
    '';
  };
  systemd.timers.nix-phobos = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "10s";
      OnUnitInactiveSec = "1min";
      AccuracySec = "5s";
    };
  };
  # Builds (agents', hestia-switch's, the prebuild's) yield to the services:
  # a kernel module build at load 23 slowed Postgres, Home Assistant and the
  # agents. Batch and the lowest best-effort IO, not idle, so a switch still
  # makes progress under sustained load.
  nix.daemonCPUSchedPolicy = "batch";
  nix.daemonIOSchedClass = "best-effort";
  nix.daemonIOSchedPriority = 7;
  systemd.services.nix-daemon.serviceConfig = {
    CPUWeight = 20;
    IOWeight = 20;
  };
  services.journald.settings.Journal.SystemMaxUse = "1G";
  # A week of generations stays for rollback. Agent dev shells and builds
  # left ~45G of dead paths between weekly runs, so collect daily. A weekly
  # optimise also dedupes the existing store, which auto-optimise-store
  # would not.
  nix.gc = {
    automatic = true;
    dates = "daily";
    randomizedDelaySec = "1h";
    options = "--delete-older-than 7d";
  };
  nix.optimise = {
    automatic = true;
    dates = [ "weekly" ];
  };

  # Builds GitHub main at night when it has moved, so hestia-switch finds the
  # system already in the store and only activates. The out-link is a GC
  # root: the daily collection above would otherwise delete a build left
  # waiting. Each build replaces the link, so only the latest is kept. Runs
  # as the user, like hestia-switch, so both build the same flake; start it
  # by hand with `sudo systemctl start hestia-prebuild`.
  #
  # The limits below hold the nix client (evaluation, ~1.6 GB). The
  # derivations themselves build in nix-daemon, at its low priority above.
  systemd.services.hestia-prebuild = {
    description = "Build systems main ahead of hestia-switch";
    path = [
      pkgs.git
      pkgs.openssh
      pkgs.util-linux
      config.nix.package
    ];
    serviceConfig = {
      Type = "oneshot";
      User = username;
      Nice = 19;
      IOSchedulingClass = "idle";
      CPUSchedulingPolicy = "idle";
      CPUWeight = 20;
      IOWeight = 20;
      MemoryHigh = "4G";
      MemoryMax = "6G";
    };
    script = ''
      repo=/etc/nixos-repo
      link=$HOME/.cache/hestia-prebuild
      mkdir -p "$(dirname "$link")"
      # One at a time, also when started by hand during a timer run.
      exec 9>"$link.lock"
      flock -n 9 || exit 0
      flock "$repo/.git/hestia-fetch.lock" git -C "$repo" fetch -q origin main
      rev=$(git -C "$repo" rev-parse origin/main)
      if [ -e "$link" ] && [ "$(cat "$link.rev" 2>/dev/null)" = "$rev" ]; then
        exit 0
      fi
      nix build --out-link "$link" \
        "git+file://$repo?dir=infra&rev=$rev#nixosConfigurations.hestia.config.system.build.toplevel"
      echo "$rev" >"$link.rev"
    '';
  };
  systemd.timers.hestia-prebuild = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 03:30";
      RandomizedDelaySec = "1h";
      Persistent = true;
    };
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
      ConnectTimeout 5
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

  systemd.services.sops-age-key = ageKey "root" "sops-nix";
  systemd.services.openwrt-age-key = ageKey username "openwrt-deploy";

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
      (import ../framework-key.nix)
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBHSw1Hq0dCnEC2j78BqNKzP+hrn+MLppWELfHgVNCaG"
      # ares, the Windows gaming PC.
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKO0blqBRE0gg6hBYrsV3a9g5jvfIMWdPkhOkvSjawNH ares"
      # Phobos's recovery shell, only via ares's tailnet address.
      ''from="100.64.0.27" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM9sHHxbAbs03jzl2th3q8ujLNCdOd70gS5Hb+nl+63N phobos''
    ];
  };

  users.users.root.openssh.authorizedKeys.keys = [
    (import ../framework-key.nix)
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBHSw1Hq0dCnEC2j78BqNKzP+hrn+MLppWELfHgVNCaG"
  ];

  environment.systemPackages = with pkgs; [
    hestiaSwitch
    age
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

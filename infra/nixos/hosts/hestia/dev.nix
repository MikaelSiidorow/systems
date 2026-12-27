{
  options,
  pkgs,
  inputs,
  username,
  ...
}:
let
  dockerHost = "unix:///run/user/1000/docker.sock";
  # Playwright checks the browsers' libraries with ldd, which cannot see the
  # nix-ld ones below, and refuses to launch browsers that run fine.
  playwright.PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "true";
in
{
  # Rootless, so containers get no more access than the agents T3 runs as
  # the user; the docker group would be root without a sudo password.
  virtualisation.docker.rootless = {
    enable = true;
    setSocketVariable = true;
    daemon.settings = {
      log-opts.max-size = "10m";
      # Harness image rebuilds refilled ~20G of build cache within a day of a
      # prune; BuildKit's own GC trims it after each build.
      builder.gc = {
        enabled = true;
        defaultMaxUsedSpace = "10GB";
      };
    };
  };

  # Agent containers run here, outside t3code.service's memory cap, and have
  # peaked at 5G. Cap them too, so a container OOMs before the host does.
  systemd.user.services.docker.serviceConfig = {
    MemoryHigh = "5G";
    MemoryMax = "6G";
  };

  # A crashed Playwright Chromium's core ran past systemd-coredump's 5 minute
  # limit after writing 7.5G and taking 4.5G of memory, leaving a failed unit
  # that fired NodeSystemdServiceFailed. Cores are now cut at 2G, and past 1G
  # get no stack trace; keep the caps unequal, since a core cut to exactly
  # ProcessSizeMax still gets one.
  systemd.coredump.settings.Coredump = {
    ProcessSizeMax = "1G";
    ExternalSizeMax = "2G";
  };

  # T3 starts terminals and agents itself, without a login shell.
  systemd.services.t3code = {
    path = [ pkgs.docker ];
    environment = {
      DOCKER_HOST = dockerHost;
      inherit (playwright) PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS;
    };
  };

  environment.variables = playwright;

  # Lets agents here drive Amp threads (`amp threads continue <id>`); `agy` is Antigravity.
  # From llm-agents: nixpkgs stable trails Amp and Antigravity releases by months.
  # Never route Antigravity OAuth through CLIProxyAPI; Google bans accounts for it.
  environment.systemPackages = [
    inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.amp
    inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.antigravity-cli
  ];

  # Volumes stay, since they hold the dev databases. The age filter spares a
  # week of build cache, so a size cap stops Rust builds filling the disk.
  systemd.user.services.docker-prune = {
    description = "Prune unused Docker images, containers, networks and build cache";
    unitConfig.ConditionUser = username;
    environment.DOCKER_HOST = dockerHost;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = [
        "${pkgs.docker}/bin/docker system prune --all --force --filter until=168h"
        "${pkgs.docker}/bin/docker builder prune --force --max-used-space 20GB"
      ];
    };
  };
  systemd.user.timers.docker-prune = {
    wantedBy = [ "timers.target" ];
    unitConfig.ConditionUser = username;
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "1h";
    };
  };

  systemd.user.services.artifact-cleanup = {
    description = "Remove old game test outputs and worktree caches";
    unitConfig.ConditionUser = username;
    path = [ pkgs.git ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -I ${./artifact_cleanup.py} --apply";
      Nice = 15;
      IOSchedulingClass = "idle";
    };
  };
  systemd.user.timers.artifact-cleanup = {
    wantedBy = [ "timers.target" ];
    unitConfig.ConditionUser = username;
    timerConfig = {
      OnCalendar = "*-*-* 05:15:00";
      Persistent = true;
      RandomizedDelaySec = "15min";
    };
  };

  # Prebuilt binaries (Playwright's browsers, npm and LSP downloads) expect a
  # generic Linux loader and libraries.
  programs.nix-ld = {
    enable = true;
    # Setting the list replaces the defaults (libstdc++, zlib, openssl, ...).
    libraries =
      options.programs.nix-ld.libraries.default
      ++ (with pkgs; [
        # Playwright Chromium and Firefox.
        alsa-lib
        at-spi2-atk
        at-spi2-core
        atk
        cairo
        cups
        dbus
        dbus-glib
        expat
        fontconfig
        freetype
        gdk-pixbuf
        glib
        gtk3
        libdrm
        libgbm
        libxkbcommon
        mesa
        nspr
        nss
        pango
        systemd
        libx11
        libxcomposite
        libxcursor
        libxdamage
        libxext
        libxfixes
        libxi
        libxrandr
        libxrender
        libxtst
        libxcb
        libxshmfence
        libxscrnsaver
      ]);
  };
}

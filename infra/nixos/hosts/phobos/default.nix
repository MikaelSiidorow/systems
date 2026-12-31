{
  config,
  inputs,
  pkgs,
  username,
  ...
}:
let
  agentPkgs = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
  heavy = pkgs.writeScriptBin "heavy" ''
    #!${pkgs.python3}/bin/python3 -I
    ${builtins.readFile ./heavy.py}
  '';
  # Match Hirsi's client. Stable still has sccache 0.19.
  sccache = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system}.sccache;
  dockerHost = "unix:///run/user/1000/docker.sock";
  testUser = config.users.users.${username};
  # Hestia's id_ed25519_ares.
  hestiaKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOHegJFqJw57FKfiH3wnYId7EwJA76JcuZvqmOFD+7Ot hestia";
  # Claude installs into ~/.local/bin, ahead of the proxy on PATH. Only the
  # installer gets a separate home. Sessions still use the real ~/.claude.
  claudeHome = "$HOME/.local/share/claude-native";
  installClaude = pkgs.writeShellScript "install-claude" ''
    home="${claudeHome}"
    ${pkgs.coreutils}/bin/mkdir -p "$home"
    # Claude locks a running version only if it lives in the session's data dir.
    exec ${pkgs.coreutils}/bin/env -i HOME="$home" \
      XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state" \
      PATH="/run/current-system/sw/bin:$home/.local/bin" \
      ${agentPkgs.claude-code}/bin/claude install latest
  '';
  claudeNative = pkgs.writeShellApplication {
    name = "claude";
    runtimeInputs = [
      pkgs.bubblewrap
      pkgs.socat
    ];
    text = ''
      native="${claudeHome}/.local/bin/claude"
      [[ -x $native ]] || ${installClaude} >&2
      # Leave updates to the timer so they use the installer's home too.
      export DISABLE_AUTOUPDATER=1 DISABLE_INSTALLATION_CHECKS=1
      # Preserve the packaged CLI's defaults and caller overrides.
      export FORCE_AUTOUPDATE_PLUGINS="''${FORCE_AUTOUPDATE_PLUGINS-1}"
      export CLAUDE_CODE_CERT_STORE="''${CLAUDE_CODE_CERT_STORE-system}"
      export DISABLE_NON_ESSENTIAL_MODEL_CALLS="''${DISABLE_NON_ESSENTIAL_MODEL_CALLS-1}"
      exec "$native" "$@"
    '';
  };
  # Both run through Hestia's CLIProxyAPI on the tailnet, which phobos reaches
  # as ares, so phobos holds no logins of its own.
  claude = import ../../../../modules/claude-proxy.nix {
    inherit pkgs;
    claude = claudeNative;
    name = "claude";
  };
  codex = import ../../../../modules/codex-proxy.nix {
    inherit pkgs;
    codex = codexNative;
  };
  codexNative = import ../../../../modules/codex-native.nix { inherit pkgs; };
  agentUpdate = name: command: {
    description = "Update the native ${name} build";
    startAt = "daily";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    environment.HOME = "/home/${username}";
    serviceConfig = {
      Type = "oneshot";
      User = username;
      ExecStart = command;
    };
  };
  # Own Google login, never CLIProxyAPI (Google bans accounts for it).
  antigravity = agentPkgs.antigravity-cli;
  t3code = import ../../../../modules/t3code {
    inherit
      pkgs
      inputs
      claude
      codex
      antigravity
      ;
  };
in
{
  # NixOS inside WSL2 on ares, the Windows gaming PC. See README.md.
  imports = [
    ../ares-t3.nix
    inputs.home-manager.nixosModules.home-manager
    ../katalystd.nix
  ];

  wsl = {
    enable = true;
    defaultUser = username;
    # Agents work here; keep them out of the Windows drive and off .exe's.
    # Windows-only work goes through `ssh ares`.
    wslConf = {
      automount.enabled = false;
      interop = {
        enabled = false;
        appendWindowsPath = false;
      };
    };
    interop.register = false;
  };

  networking.hostName = "phobos";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
  };
  # WSL is often off overnight. Catch up on missed runs, keeping rollback
  # generations and yielding to interactive work on ares.
  nix.gc = {
    automatic = true;
    dates = "daily";
    persistent = true;
    randomizedDelaySec = "10min";
  };
  systemd.services.nix-gc.serviceConfig = {
    Nice = 19;
    IOSchedulingClass = "idle";
  };

  # No local passwordless sudo or Nix trust. Agents can still reach root
  # through Hestia's deploy key via the recovery shell below.
  security.sudo.wheelNeedsPassword = true;

  # Windows's own OpenSSH has port 22 on ares. Hestia reaches this one through
  # it, on ares's loopback (`ProxyJump ares`).
  services.openssh = {
    enable = true;
    ports = [ 2222 ];
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
  users.users.${username} = {
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = [
      (import ../framework-key.nix)
      hestiaKey
    ];
    # Keeps the user's rootless Docker up without a login; T3 runs as a
    # system service.
    linger = true;
  };
  users.users.root.openssh.authorizedKeys.keys = [ hestiaKey ];

  # Reach Hestia over the tailnet even when its T3 server is down.
  programs.ssh.extraConfig = ''
    Host hestia
      HostName hestia.vpn.miksu.app
      User ${username}
      IdentityFile ~/.ssh/id_ed25519_hestia
      IdentitiesOnly yes
      IdentityAgent none
      StrictHostKeyChecking yes
  '';
  programs.ssh.knownHosts.hestia = {
    hostNames = [ "hestia.vpn.miksu.app" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN5EnbyFToqAoGfMv3vLl0pCr41ZQ9+F9U0zhQecvq7t";
  };

  # One shared budget for disposable Hirsi PostgreSQL fixtures. Keep the
  # underlying directory root-only so a missing mount fails closed.
  systemd.mounts = [
    {
      description = "Hirsi PostgreSQL fixtures";
      wantedBy = [ "local-fs.target" ];
      what = "tmpfs";
      where = "/run/hirsi-pg";
      type = "tmpfs";
      mountConfig.DirectoryMode = "0700";
      options = builtins.concatStringsSep "," [
        "size=1G"
        "mode=0700"
        "uid=${toString testUser.uid}"
        "gid=${toString config.users.groups.${testUser.group}.gid}"
        "nodev"
        "nosuid"
        "noswap"
      ];
    }
  ];

  # Dev stacks and heavy checks run here to keep load off Hestia. Rootless,
  # as on Hestia, since the docker group would be root without a password.
  virtualisation.docker.rootless = {
    enable = true;
    setSocketVariable = true;
    daemon.settings = {
      log-opts.max-size = "10m";
      # Containers run in their own scopes, outside docker.service, so a cap
      # on the service wouldn't reach them; put them in a capped slice.
      cgroup-parent = "docker.slice";
    };
  };
  # Rootless BuildKit runs build steps in the daemon's own cgroup, so the
  # daemon goes in the slice too.
  systemd.user.services.docker.serviceConfig.Slice = "docker.slice";
  # Below WSL's 24GB, so containers and builds OOM before phobos does.
  systemd.user.slices.docker.sliceConfig = {
    MemoryHigh = "8G";
    MemoryMax = "10G";
  };

  systemd.user.services.docker-prune = {
    description = "Trim unused Docker build cache and old dangling images";
    unitConfig.ConditionUser = username;
    requires = [ "docker.service" ];
    after = [ "docker.service" ];
    environment.DOCKER_HOST = dockerHost;
    serviceConfig.Type = "oneshot";
    path = [
      pkgs.docker
      pkgs.util-linux
    ];
    script = ''
      # Yield to any Hirsi job or queued timing run: build cache pruning can
      # skew exclusive benchmarks, and Hirsi can reuse untagged images by ID
      # whose reproducible builds are dated 1980.
      lock="$XDG_RUNTIME_DIR/hirsi-host.lock"
      exec 8>>"$lock.intent"
      flock -n 8 || exit 0
      exec 9>>"$lock"
      flock -n 9 || exit 0
      exec 8>&-

      docker builder prune --force --max-used-space 20GB
      docker image prune --force --filter until=168h
    '';
  };
  systemd.user.timers.docker-prune = {
    wantedBy = [ "timers.target" ];
    unitConfig.ConditionUser = username;
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "10min";
    };
  };

  systemd.user.services.saha-heavy = {
    description = "Publish Phobos job timings to Saha on Hestia";
    unitConfig = {
      ConditionUser = username;
      ConditionPathExists = "%h/.local/state/saha-heavy/jobs.db";
    };
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "45s";
    };
    path = with pkgs; [
      coreutils
      diffutils
      openssh
      rsync
      sqlite
    ];
    script = builtins.readFile ./publish-heavy.sh;
  };
  systemd.user.timers.saha-heavy = {
    wantedBy = [ "timers.target" ];
    unitConfig.ConditionUser = username;
    timerConfig.OnCalendar = "*:0/5";
  };

  systemd.user.slices.heavy.sliceConfig = {
    CPUWeight = 25;
    IOWeight = 25;
  };

  # Manual start keeps the server out of the PostgreSQL storage baseline.
  # The lingering user manager keeps it alive across SSH sessions.
  systemd.user.services.hirsi-sccache = {
    description = "Shared local compiler cache for Hirsi";
    unitConfig.ConditionUser = username;
    serviceConfig = {
      Type = "exec";
      # Ignore remote backends from the user manager and personal config.
      ExecStart = builtins.concatStringsSep " " [
        "${pkgs.coreutils}/bin/env"
        "-i"
        "HOME=%h"
        "PATH=\${PATH}"
        "SCCACHE_CONF=/dev/null"
        "SCCACHE_START_SERVER=1"
        "SCCACHE_NO_DAEMON=1"
        "SCCACHE_IDLE_TIMEOUT=0"
        "SCCACHE_SERVER_UDS=%t/hirsi-sccache/server.sock"
        "SCCACHE_DIR=%C/hirsi-sccache"
        "SCCACHE_CACHE_SIZE=10G"
        "SCCACHE_DIRECT=false" # Avoid a second 10 GiB preprocessor cache.
        "${sccache}/bin/sccache"
      ];
      Restart = "always"; # A client's --stop-server exits successfully.
      RuntimeDirectory = "hirsi-sccache";
      RuntimeDirectoryMode = "0700";
      CacheDirectory = "hirsi-sccache";
      CacheDirectoryMode = "0700";
      MemoryAccounting = true;
      IOAccounting = true;
    };
  };

  environment.systemPackages = [
    heavy
    t3code
    claude
    codex
    antigravity
  ];

  # Agents commit here too; the same identity as on Hestia.
  programs.git = {
    enable = true;
    config.user = {
      name = "Mikael Siidorow";
      email = "mikael@siidorow.com";
    };
    # phobos has no SSH key for GitHub, only gh's HTTPS login, so fetch
    # private git+ssh flake inputs (such as hirsi) over HTTPS instead.
    config.url."https://github.com/".insteadOf = [
      "ssh://git@github.com/"
      "git@github.com:"
    ];
  };

  # Loopback only. Hestia tunnels to it over SSH and serves it on the tailnet
  # at https://phobos.vpn.miksu.app:3774 (see hestia/phobos-t3.nix). It uses
  # 3774 rather than T3's 3773: T3 names its session cookie after the port,
  # and Hestia's T3 on the same hostname already has 3773.
  systemd.services.t3code = {
    description = "T3 Code agent server";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [
      heavy
      claude
      codex
      pkgs.git
      pkgs.gh
      pkgs.openssh
      pkgs.ripgrep
      pkgs.docker
    ];
    environment = {
      HOME = "/home/${username}";
      # T3 starts terminals and agents without a login shell.
      DOCKER_HOST = dockerHost;
    };
    serviceConfig = {
      User = username;
      WorkingDirectory = "/home/${username}";
      ExecStart = "${t3code}/bin/t3 serve --host 127.0.0.1 --port 3774";
      Restart = "on-failure";
      RestartSec = 5;
      UMask = "0077";
      # Headless startup prints a pairing credential; keep it out of the journal.
      StandardOutput = "null";
    };
  };

  # Runs alongside t3code.service (:3774, ~/.t3) on its own port and state dir.
  # Provision /etc/katalyst/phobos.token as root (0400) before starting.
  services.katalystd = {
    enable = true;
    user = username;
    tokenFile = "/etc/katalyst/phobos.token";
    t3Bin = "${t3code}/bin/t3";
    t3Url = "http://127.0.0.1:3775";
    t3Home = "/home/${username}/.katalyst-t3";
    capabilities = [
      "linux"
      "amd64"
      "docker"
    ];
    extraPath = [
      claude
      codex
      pkgs.gh
      pkgs.openssh
      pkgs.ripgrep
      pkgs.docker
    ];
    extraEnvironment = {
      DOCKER_HOST = dockerHost;
      KATALYST_CONTROL_PLANE_URL = "https://katalyst.miksu.app";
      KATALYST_MACHINE_ID = "phobos";
    };
  };

  # Stay skipped on a fresh WSL image until /etc/katalyst/phobos.token is provisioned.
  systemd.services.katalystd.unitConfig.ConditionPathExists = "/etc/katalyst/phobos.token";

  # Native Claude expects the standard Linux ELF loader.
  programs.nix-ld.enable = true;

  # T3 runs headless and WSL is often off at midnight.
  systemd.services.claude-update = agentUpdate "Claude Code" "${installClaude}";
  systemd.services.codex-update = agentUpdate "Codex" "${codexNative}/bin/codex update";
  systemd.timers.claude-update.timerConfig.Persistent = true;
  systemd.timers.codex-update.timerConfig.Persistent = true;

  # The same shell and agent setup as Hestia (see hestia/home.nix), without
  # telemetry: Hestia's Alloy isn't reachable from here.
  programs.zsh.enable = true;
  environment.pathsToLink = [ "/share/zsh" ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    extraSpecialArgs = {
      inherit inputs;
      isDarwin = false;
    };
    users.${username} = {
      imports = [
        ../../../../modules/home/core
        ../../../../modules/home/agents/config.nix
      ];
      home.stateVersion = "26.05";

      # Let Home Manager write the credential helpers supplied by programs.gh.
      programs.git.enable = true;

      # Hestia links phobos's T3 as an environment, which needs Labs → Linked
      # environments on here too. T3 rewrites settings.json from its UI, so
      # set only this key.
      home.activation.t3LinkedEnvironments =
        inputs.home-manager.lib.hm.dag.entryAfter [ "writeBoundary" ]
          ''
            f="$HOME/.t3/userdata/settings.json"
            mkdir -p "$(dirname "$f")"
            [ -s "$f" ] || echo '{}' > "$f"
            # T3 also accepts comments and trailing commas, which jq rejects.
            if ${pkgs.jq}/bin/jq '.linkedEnvironmentsEnabled = true' "$f" > "$f.tmp"; then
              chmod 600 "$f.tmp"
              mv "$f.tmp" "$f"
            else
              rm -f "$f.tmp"
              echo "warning: could not parse $f; set linkedEnvironmentsEnabled in T3 by hand" >&2
            fi
          '';

      programs.tmux = {
        enable = true;
        clock24 = true;
        historyLimit = 50000;
        mouse = true;
        terminal = "tmux-256color";
      };
    };
  };

  system.stateVersion = "26.05";
}

{
  inputs,
  pkgs,
  username,
  ...
}:
let
  agentPkgs = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
  # Hestia's id_ed25519_ares.
  hestiaKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOHegJFqJw57FKfiH3wnYId7EwJA76JcuZvqmOFD+7Ot hestia";
  # Both run through Hestia's CLIProxyAPI on the tailnet, which phobos reaches
  # as ares, so phobos holds no logins of its own.
  claude = import ../../../../modules/claude-proxy.nix {
    inherit pkgs;
    claude = agentPkgs.claude-code;
    name = "claude";
  };
  codex = import ../../../../modules/codex-proxy.nix {
    inherit pkgs;
    inherit (agentPkgs) codex;
  };
  t3code = import ../../../../modules/t3code {
    inherit
      pkgs
      inputs
      claude
      codex
      ;
  };
in
{
  # Deliberately broken to test the CI gate; dropped before merge.
  networking.hostName = 1;
  # NixOS inside WSL2 on ares, the Windows gaming PC. See README.md.
  imports = [ inputs.home-manager.nixosModules.home-manager ];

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

  # Agents run as the user, so it gets no way to root: no passwordless sudo
  # (it has no password) and no Nix trust. Otherwise an agent could mount the
  # Windows drives that wsl.conf leaves unmounted. Hestia deploys as root;
  # Windows can still reach root with `wsl -d phobos -u root`.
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
    openssh.authorizedKeys.keys = [ hestiaKey ];
  };
  users.users.root.openssh.authorizedKeys.keys = [ hestiaKey ];

  environment.systemPackages = [
    t3code
    claude
    codex
  ];

  # Agents commit here too; the same identity as on Hestia.
  programs.git = {
    enable = true;
    config.user = {
      name = "Mikael Siidorow";
      email = "mikael@siidorow.com";
    };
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
      claude
      codex
      pkgs.git
      pkgs.gh
      pkgs.openssh
      pkgs.ripgrep
    ];
    environment.HOME = "/home/${username}";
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

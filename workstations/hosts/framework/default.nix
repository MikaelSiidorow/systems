{
  inputs,
  modulesPath,
  pkgs,
  ...
}:
let
  # Madlands needs GTK and NSS. Its Electron socket must be reachable from
  # the browser's second launch, outside steam-run's private /tmp.
  itchRuntime =
    (pkgs.steam.override {
      extraEnv.APPIMAGE_EXTRACT_AND_RUN = "1";
      extraPkgs = p: [
        p.gtk3
        p.nss
      ];
      extraProfile = ''
        export TMPDIR="$XDG_RUNTIME_DIR/itch"
        mkdir -p -m 700 "$TMPDIR"
      '';
    }).run;
  madlandsLink = pkgs.writeShellScript "madlands-link" ''
    [[ "$1" == madlands://* && -S "$HOME/.config/Madlands/SingletonSocket" ]] || exit 1
    game=("$HOME"/.config/itch/apps/madlands/Madlands-*.AppImage)
    [[ ''${#game[@]} == 1 && -x "''${game[0]}" ]] || exit 1
    # Extract the helper separately so it cannot clean up the running game.
    exec ${itchRuntime}/bin/steam-run env TMPDIR=/tmp "''${game[0]}" "$1"
  '';
  antigravity = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.antigravity-cli;
  t3code = import ../../../modules/t3code {
    inherit pkgs inputs antigravity;
    codex = import ../../../modules/codex-native.nix { inherit pkgs; };
  };
in
{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
    ./disk.nix
    ./gnome.nix
    ./plasma.nix
    ./plymouth.nix
    ./secure-boot.nix
  ];

  networking.hostName = "framework";
  networking.networkmanager.enable = true;
  services.tailscale.enable = true;
  time.timeZone = "Europe/Helsinki";

  # The shared Firefox profile gets its extensions from NUR.
  nixpkgs.overlays = [ inputs.nur.overlays.default ];
  nixpkgs.config.allowUnfreePackages = [
    "steam"
    "steam-unwrapped"
  ];
  programs.steam.enable = true;

  services.flatpak.enable = true;
  # Let Vinegar resolve GPU names from the Nix store.
  environment.sessionVariables.PCIDB_PATH = "${pkgs.hwdata}/share/hwdata/pci.ids";

  boot = {
    # Hold Space during startup to select a previous generation.
    loader.timeout = 0;
    loader.systemd-boot = {
      configurationLimit = 8;
    };
    loader.efi.canTouchEfiVariables = true;
    consoleLogLevel = 3;
    kernelParams = [
      "quiet"
      # The Intel xe driver loads after disk unlock.
      "plymouth.use-simpledrm"
      "systemd.show_status=auto"
      "udev.log_level=3"
    ];
    kernelPackages = pkgs.linuxPackages_latest;
    # Storage and keyboards must work before the encrypted root is open.
    initrd.availableKernelModules = [
      "vmd"
      "nvme"
      "xhci_pci"
      "usbhid"
      "intel_lpss_pci"
      "i2c_hid_acpi"
      "hid_multitouch"
    ];
  };
  hardware.enableRedistributableFirmware = true;
  hardware.bluetooth.enable = true;
  zramSwap.enable = true;

  # The Goodix reader can stay busy across suspend and miss GNOME unlocks.
  systemd.services.fprintd-resume = {
    description = "Restart the fingerprint reader after suspend";
    wantedBy = [ "suspend.target" ];
    after = [ "systemd-suspend.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.systemd}/bin/systemctl restart fprintd.service";
    };
  };

  services.xserver.xkb.layout = "fi";
  console = {
    keyMap = "fi"; # Match loadkeys on the installer at the LUKS prompt.
    earlySetup = true;
  };

  # Resolve nixpkgs#... against the same revision as the installed system.
  nix.registry.nixpkgs.flake = inputs.nixpkgs;
  # Numtide publishes prebuilt llm-agents dependencies, including T3's Rust helpers.
  nix.settings = {
    extra-substituters = [ "https://cache.numtide.com" ];
    extra-trusted-public-keys = [ "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g=" ];
  };
  environment.systemPackages = [
    pkgs.gnumake
    antigravity
    t3code
    # Keep Electron on the same encrypted catalog across GNOME and Plasma.
    (pkgs.symlinkJoin {
      name = "framework-t3code-desktop";
      paths = [ t3code.desktop ];
      nativeBuildInputs = [ pkgs.makeWrapper ];
      postBuild = ''
        # T3 registers this launcher for t3code:// links on startup.
        wrapProgram "$out/bin/t3code-desktop" \
          --set T3CODE_DESKTOP_LAUNCHER_PATH "$out/bin/t3code-desktop" \
          --add-flags "--password-store=gnome-libsecret"
      '';
    })
  ]
  ++ t3code.direnvProviders;
  # The upstream Claude binary needs the standard Linux ELF loader.
  programs.nix-ld.enable = true;
  programs.git = {
    enable = true;
    lfs.enable = true;
  };
  programs.ssh.extraConfig = ''
    Host hestia olympus ares phobos
      IdentityFile ~/.ssh/id_ecdsa
      IdentitiesOnly yes

    Host olympus
      User root

    Host ares
      User User

    Host phobos
      HostName 127.0.0.1
      Port 2222
      ProxyJump ares
      HostKeyAlias phobos
  '';
  programs.zsh.enable = true;
  users.users.mikaelsiidorow = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "networkmanager"
    ];
    shell = pkgs.zsh;
  };

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    extraSpecialArgs = {
      inherit inputs;
      pkgs-unstable = inputs.nixpkgs-unstable.legacyPackages.${pkgs.stdenv.hostPlatform.system};
      isDarwin = false;
    };
    users.mikaelsiidorow = { config, pkgs-unstable, ... }: {
      imports = [
        ../../../modules/home/core
        ../../../modules/home/agents
        ../../home/firefox.nix
        ../../home/git.nix
        ../../home/rbw.nix
        inputs.nix-flatpak.homeManagerModules.nix-flatpak
        inputs.sops-nix.homeManagerModules.sops
        ./github.nix
      ];
      # Only provision the signing key on this laptop.
      sops = {
        age.keyFile = "${config.xdg.configHome}/sops/age/keys.txt";
        secrets."ssh/git_signing_key" = {
          sopsFile = ../../secrets/secrets.yaml;
          path = "${config.home.homeDirectory}/.ssh/git_signing_key";
          mode = "0600";
        };
      };
      systemd.user.services.sops-nix.Unit.ConditionPathExists = config.sops.age.keyFile;

      services.flatpak.packages = [ "org.vinegarhq.Sober" ];

      xdg.desktopEntries.madlands = {
        name = "Madlands";
        noDisplay = true;
        exec = "${madlandsLink} %u";
        mimeType = [ "x-scheme-handler/madlands" ];
      };

      home.packages = [
        pkgs-unstable.vesktop
        (pkgs.itch.override { steam-run = itchRuntime; })
        pkgs.vinegar

        # Project-specific toolchains stay in dev shells.
        inputs.node-runtime.legacyPackages.${pkgs.stdenv.hostPlatform.system}.nodejs_26
        pkgs.pnpm_12
        pkgs.python3
        pkgs.uv
        pkgs.nixfmt
        pkgs.shellcheck
        pkgs.shfmt
      ];
      home.stateVersion = "26.11";
    };
  };

  system.stateVersion = "26.11";
}

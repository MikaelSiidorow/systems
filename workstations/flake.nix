{
  description = "Mikael's multi-platform Nix configuration";

  inputs = {
    # Default package set: stable release branch for broad desktop/system use.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-flatpak.url = "github:gmodena/nix-flatpak/v0.8.0";
    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote/v1.2.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    determinate.url = "https://flakehub.com/f/DeterminateSystems/determinate/3";

    # Fast lane for browsers and selected fast-moving desktop apps.
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Drop once the pinned Node 26 runtimes include the JSON.parse fix.
    node-runtime.url = "github:NixOS/nixpkgs/611f667e3964bf6fb3bd7f1e7e92051155cbb303";

    # Darwin (macOS) support; keep the release aligned with nixpkgs.
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/nix-darwin-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Home-manager for user environment
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Declarative secret management
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Prebuilt nix-index database and comma command lookup
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Homebrew integration for macOS. Taps are pinned for reproducibility.
    nix-homebrew.url = "github:zhaofengli-wip/nix-homebrew/main";
    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };

    # Nix User Repository (Firefox extensions, etc.)
    nur = {
      url = "github:nix-community/NUR";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Installer and offline fallback for the native Claude Code launcher.
    claude-code-nix = {
      url = "github:sadjow/claude-code-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Keep client and server together; Renovate updates both revision pins.
    llm-agents.url = "github:numtide/llm-agents.nix/58a16a31ac76f5b75393c8351f836236ea570650";

    # OpenCode with automatic updates (for NixOS/Linux)
    opencode-nix = {
      url = "github:dan-online/opencode-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      nix-darwin,
      home-manager,
      nix-homebrew,
      homebrew-core,
      homebrew-cask,
      nur,
      ...
    }@inputs:
    let
      darwinUsername = "mikael";

      supportedSystems = [
        "aarch64-darwin"
        "x86_64-linux"
      ];

      mkPkgsUnstable =
        system:
        import nixpkgs-unstable {
          inherit system;
          config.allowUnfree = true;
        };

      # Custom mergiraf with tree-sitter-po grammar for PO/gettext merge support
      mergirafOverlay = final: _: {
        mergiraf = final.callPackage ./pkgs/mergiraf-custom { };
      };

      # Skip direnv's checkPhase on darwin. Its test suite forks subshells
      # that hang inside nix's macOS sandbox, and aarch64-darwin binary
      # caches often lag behind, forcing source builds that deadlock.
      direnvOverlay = _: prev: {
        direnv = prev.direnv.overrideAttrs (_: {
          doCheck = false;
        });
      };

      # Darwin hosts: attr key is the LocalHostName (must match
      # `scutil --get LocalHostName`, which is what darwin-rebuild uses
      # to resolve the default flake target). `hostname` is the
      # directory under hosts/.
      darwinHosts = {
        "Mikael-MacBook-Pro-H7D6Q4TMVY" = {
          system = "aarch64-darwin";
          hostname = "mbp";
        };
      };

      # Helper function to create a darwin system
      mkDarwinSystem =
        {
          system,
          username,
          hostname,
          extraModules ? [ ],
        }:
        let
          pkgs-unstable = mkPkgsUnstable system;
        in
        nix-darwin.lib.darwinSystem {
          inherit system;
          specialArgs = {
            inherit
              self
              inputs
              pkgs-unstable
              username
              ;
          };
          modules = [
            # Custom package overlays
            {
              nixpkgs.overlays = [
                mergirafOverlay
                direnvOverlay
                nur.overlays.default
              ];
            }

            {
              imports = [ ./hosts/${hostname} ];
              nixpkgs.hostPlatform = system;
            }

            # Homebrew integration
            nix-homebrew.darwinModules.nix-homebrew
            {
              nix-homebrew = {
                enable = true;
                user = username;
                # Pinning homebrew-core enables offline mode.
                taps = {
                  "homebrew/homebrew-core" = homebrew-core;
                  "homebrew/homebrew-cask" = homebrew-cask;
                };
                mutableTaps = false;
                autoMigrate = true;
              };
            }

            # Home-manager integration
            home-manager.darwinModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "backup";
                extraSpecialArgs = {
                  inherit inputs pkgs-unstable hostname;
                  isDarwin = true;
                };
                users.${username} = import ./home;
              };
            }
          ]
          ++ extraModules;
        };
    in
    {
      nixosConfigurations.framework = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit inputs; };
        modules = [
          inputs.nixos-hardware.nixosModules.framework-intel-core-ultra-series3
          inputs.disko.nixosModules.disko
          inputs.determinate.nixosModules.default
          home-manager.nixosModules.home-manager
          ./hosts/framework
        ];
      };

      # Darwin (macOS) configurations
      darwinConfigurations = builtins.mapAttrs (
        _: host:
        mkDarwinSystem {
          inherit (host) system hostname;
          username = darwinUsername;
        }
      ) darwinHosts;

      # Standalone package for testing: nix build .#packages.aarch64-darwin.mergiraf
      packages = builtins.listToAttrs (
        map (system: {
          name = system;
          value =
            let
              pkgs = import nixpkgs { inherit system; };
            in
            {
              mergiraf = pkgs.callPackage ./pkgs/mergiraf-custom { };
            };
        }) supportedSystems
      );

      # Pinned repository tooling used by the Makefile.
      devShells = builtins.listToAttrs (
        map (
          system:
          let
            pkgs = nixpkgs.legacyPackages.${system};
          in
          {
            name = system;
            value.checks = pkgs.mkShellNoCC {
              packages = with pkgs; [
                deadnix
                nixfmt
                oxfmt
                shellcheck
                shfmt
                statix
                treefmt
              ];
            };
          }
        ) supportedSystems
      );

      apps.aarch64-darwin.darwin-rebuild = {
        type = "app";
        program = "${nix-darwin.packages.aarch64-darwin.darwin-rebuild}/bin/darwin-rebuild";
        meta.description = "Run the locked nix-darwin rebuild CLI";
      };

      # Formatter configuration for `nix fmt`
      formatter = {
        aarch64-darwin = nixpkgs.legacyPackages.aarch64-darwin.nixfmt-tree;
        x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt-tree;
      };
    };
}

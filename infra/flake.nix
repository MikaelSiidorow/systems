{
  description = "Infrastructure NixOS configurations";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Home Assistant moves faster than the stable NixOS release.
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";

    # Drop once the pinned Node 26 runtimes include the JSON.parse fix.
    node-runtime.url = "github:NixOS/nixpkgs/611f667e3964bf6fb3bd7f1e7e92051155cbb303";

    # Keep client and server together; Renovate updates both revision pins.
    llm-agents.url = "github:numtide/llm-agents.nix/58a16a31ac76f5b75393c8351f836236ea570650";

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # NixOS on WSL2, for phobos.
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Home-manager on Hestia, sharing modules/home/core with the workstations.
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Prebuilt nix-index database, imported by modules/home/core.
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Saha (nixosModules.default): its own nixpkgs, which has the pnpm and
    # Node it builds with. Private, so over SSH.
    saha.url = "git+ssh://git@github.com/MikaelSiidorow/saha";

    # Katalyst (nixosModules.katalystd). Private, so over SSH.
    katalyst.url = "git+ssh://git@github.com/KatalystSoftware/katalyst";
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      deploy-rs,
      disko,
      sops-nix,
      ...
    }:
    {
      apps.x86_64-linux = {
        deploy = deploy-rs.apps.x86_64-linux.default;
      };

      nixosConfigurations = {
        olympus = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          modules = [
            disko.nixosModules.disko
            sops-nix.nixosModules.sops
            ./nixos/hosts/olympus/configuration.nix
            # The deploy smoke test checks olympus runs the deployed commit.
            { system.configurationRevision = self.rev or self.dirtyRev or null; }
          ];
        };

        hestia = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit inputs;
            username = "mikaelsiidorow";
          };
          modules = [
            disko.nixosModules.disko
            ./nixos/hosts/hestia/disk-config.nix
            ./nixos/hosts/hestia/hardware-configuration.nix
            ./nixos/hosts/hestia/default.nix
          ];
        };

        phobos = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs = {
            inherit inputs;
            username = "mikaelsiidorow";
          };
          modules = [
            inputs.nixos-wsl.nixosModules.default
            ./nixos/hosts/phobos/default.nix
          ];
        };
      };

      deploy = {
        nodes = {
          olympus = {
            hostname = "89.167.124.71";
            sshUser = "root";
            profiles.system = {
              user = "root";
              path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.olympus;
            };
          };

          hestia = {
            hostname = "hestia.home.arpa";
            sshUser = "root";
            profiles.system = {
              user = "root";
              path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.hestia;
            };
          };

          # Only up while ares runs. `phobos` is an SSH alias on Hestia that
          # jumps through ares's Windows OpenSSH. Deploys as root: the user on
          # phobos runs agents and has no sudo.
          phobos = {
            hostname = "phobos";
            sshUser = "root";
            profiles.system = {
              user = "root";
              path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.phobos;
            };
          };
        };
      };

      # Nixpkgs 26.11 dropped x86_64-darwin.
      checks = builtins.mapAttrs (system: deployLib: deployLib.deployChecks self.deploy) (
        removeAttrs deploy-rs.lib [ "x86_64-darwin" ]
      );

      # Repository tooling; the root .envrc loads it. `make k8s-check` runs the
      # same checks as CI.
      devShells =
        nixpkgs.lib.genAttrs
          [
            "x86_64-linux"
            "aarch64-darwin"
          ]
          (system: {
            default = nixpkgs.legacyPackages.${system}.mkShellNoCC {
              packages = with nixpkgs.legacyPackages.${system}; [
                age
                kubeconform
                kubernetes-helm
                kustomize
                opentofu
                oxfmt
                sops
                yq-go
              ];
            };
          });
    };
}

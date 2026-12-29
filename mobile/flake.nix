{
  description = "Nix-on-Droid configurations for mobile devices";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-on-droid = {
      url = "github:nix-community/nix-on-droid/master";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      home-manager,
      nix-on-droid,
      ...
    }@inputs:
    let
      pkgs = import nixpkgs {
        system = "aarch64-linux";
        overlays = [ nix-on-droid.overlays.default ];
      };
    in
    {
      nixOnDroidConfigurations = {
        iris = nix-on-droid.lib.nixOnDroidConfiguration {
          inherit pkgs;
          extraSpecialArgs = { inherit inputs; };
          home-manager-path = home-manager.outPath;
          modules = [ ./hosts/iris ];
        };
        default = self.nixOnDroidConfigurations.iris;
      };
    };
}

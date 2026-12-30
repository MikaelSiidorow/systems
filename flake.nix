{
  description = "Development tools for systems";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { nixpkgs, ... }:
    {
      devShells = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-darwin" ] (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShellNoCC {
            packages = with pkgs; [
              age
              kubeconform
              kubernetes-helm
              kustomize
              opentofu
              oxfmt
              python3
              sops
              yq-go
            ];
          };
        }
      );
    };
}

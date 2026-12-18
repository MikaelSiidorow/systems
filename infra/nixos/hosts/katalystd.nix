{ inputs, pkgs, ... }:
let
  system = pkgs.stdenv.hostPlatform.system;
  daemon = inputs.katalyst.packages.${system}.katalystd;
  nodejs-slim = inputs.node-runtime.legacyPackages.${system}.nodejs-slim_26;
in
{
  imports = [ inputs.katalyst.nixosModules.katalystd ];

  # Keep the daemon entry point. The underlying package defaults to the supervisor.
  services.katalystd.package = (daemon.override { inherit nodejs-slim; }) // {
    inherit (daemon) meta;
  };
}

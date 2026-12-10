{
  config,
  inputs,
  pkgs,
  username,
  ...
}:
{
  imports = [ inputs.katalyst.nixosModules.katalystd ];

  sops.secrets.katalyst-machine-token = {
    sopsFile = ../../../secrets/katalyst-hestia.yaml;
    mode = "0400";
    restartUnits = [ "katalystd.service" ];
  };

  sops.templates."katalystd.env" = {
    mode = "0400";
    restartUnits = [ "katalystd.service" ];
    content = ''
      KATALYST_CONTROL_PLANE_URL=https://katalyst.miksu.app
      KATALYST_MACHINE_ID=hestia
      KATALYST_MACHINE_TOKEN=${config.sops.placeholder.katalyst-machine-token}
    '';
  };

  services.katalystd = {
    enable = true;
    user = username;
    environmentFile = config.sops.templates."katalystd.env".path;
    t3Bin = "/run/current-system/sw/bin/t3";
    t3Url = "http://127.0.0.1:3775";
    t3Home = "/home/${username}/.katalyst-t3";
    capabilities = [
      "linux"
      "amd64"
      "always-on"
    ];
    extraPath = [
      pkgs.gh
      pkgs.openssh
      pkgs.ripgrep
    ];
    after = [ "cli-proxy-api.service" ];
  };

  # Share the 9G/11G slice with t3code, keeping systemd's default OOMPolicy=stop
  # so an OOM kill of the spawned `t3 serve` child restarts the whole unit instead
  # of leaving katalystd heartbeating with a dead local server.
  systemd.services.katalystd.serviceConfig.Slice = "t3-agents.slice";
}

# Hestia only. A pin without shared token support leaves the endpoint off.
{
  config,
  lib,
  options,
  username,
  ...
}:
let
  supported = options.services.saha.web ? agentTokenFile;
in
{
  services.saha.web = lib.optionalAttrs supported {
    agentTokenFile = config.sops.secrets.saha-agent-token.path;
  };

  sops.secrets.saha-agent-token = lib.mkIf supported {
    sopsFile = ../../../secrets/saha-agents.json;
    format = "json";
    key = "token";
    owner = username;
    mode = "0400";
    restartUnits = [ "saha-web.service" ];
  };

  environment.etc."saha/saha-mcp" = lib.mkIf supported {
    source = "${config.services.saha.webPackage}/bin/saha-mcp";
  };
}

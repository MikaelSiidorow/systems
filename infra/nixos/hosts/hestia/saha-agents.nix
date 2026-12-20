# Hestia only. A rollback to a Saha pin without MCP must still evaluate,
# without installing any agent credentials.
{
  config,
  lib,
  options,
  username,
  ...
}:
let
  supported = options.services.saha.web ? agentGrantsFile;
  sopsFile = ../../../secrets/saha-agents.json;
  # SOPS keeps the opaque slot names visible. Token values and the grant
  # list (including the project names) stay encrypted in the store.
  slots = builtins.attrNames (builtins.fromJSON (builtins.readFile sopsFile)).tokens;
  secret = {
    inherit sopsFile;
    format = "json";
    mode = "0400";
  };
in
{
  services.saha.web = lib.optionalAttrs supported {
    agentGrantsFile = config.sops.secrets.saha-agent-grants.path;
  };

  sops.secrets = lib.mkIf supported (
    {
      saha-agent-grants = secret // {
        key = "grants";
        owner = "root";
        restartUnits = [ "saha-web.service" ];
      };
    }
    // lib.listToAttrs (
      map (
        slot:
        lib.nameValuePair "saha-agents/${slot}" (
          secret
          // {
            key = "tokens/${slot}";
            owner = username;
          }
        )
      ) slots
    )
  );

  environment.etc."saha/saha-mcp" = lib.mkIf supported {
    source = "${config.services.saha.webPackage}/bin/saha-mcp";
  };
}

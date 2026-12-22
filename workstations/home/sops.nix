{
  config,
  pkgs,
  ...
}:
{
  imports = [ ./rbw.nix ];

  home.packages = with pkgs; [
    age
    sops
  ];

  sops = {
    age = {
      keyFile = "${config.xdg.configHome}/sops/age/keys.txt";
      sshKeyPaths = [ ];
    };

    defaultSopsFile = ../secrets/secrets.yaml;
    defaultSopsFormat = "yaml";

    secrets."ssh/git_signing_key" = {
      path = "${config.home.homeDirectory}/.ssh/git_signing_key";
      mode = "0600";
    };

    # Keep the Hugging Face token available for model and dataset access.
    secrets."hf/token".mode = "0400";
  };

  home.sessionVariables.SOPS_AGE_KEY_FILE = config.sops.age.keyFile;
}

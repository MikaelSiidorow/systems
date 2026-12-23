{
  inputs,
  pkgs,
  ...
}:
{
  imports = [ inputs.lanzaboote.nixosModules.lanzaboote ];

  boot.lanzaboote = {
    enable = true;
    pkiBundle = "/var/lib/sbctl";
    allowUnsigned = false;
    settings.editor = false;
  };

  environment.systemPackages = [ pkgs.sbctl ];
}

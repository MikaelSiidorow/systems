{
  config,
  lib,
  pkgs,
  ...
}:
let
  defaults = config.xdg.configFile."gh/config.yml".source;
in
{
  home.packages = [ pkgs.wl-clipboard ];

  # gh auth login writes config.yml before it uploads the SSH key. Seed a
  # writable file once, after Home Manager removes its old store link.
  xdg.configFile."gh/config.yml".enable = false;
  home.activation.seedGhConfig = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
    ghConfig="${config.xdg.configHome}/gh/config.yml"
    if [[ ! -e "$ghConfig" && ! -L "$ghConfig" ]]; then
      run install -Dm600 ${defaults} "$ghConfig"
    fi
  '';
}

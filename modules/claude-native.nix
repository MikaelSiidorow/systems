# Keep the installer launcher off PATH so the shell and T3 use the same wrapper.
{ pkgs, inputs }:
let
  installer = inputs.claude-code-nix.packages.${pkgs.stdenv.hostPlatform.system}.default;
  installHome = "$HOME/.local/share/claude-native";
  update = pkgs.writeShellScript "claude-update" ''
    home="${installHome}"
    ${pkgs.coreutils}/bin/mkdir -p "$home"
    cd "$home"
    # Sessions only lock running versions under their own data directory.
    # Don't pass provider credentials or project settings to the installer.
    exec ${pkgs.coreutils}/bin/env -i HOME="$home" \
      XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state" \
      PATH="${pkgs.coreutils}/bin:/usr/bin:/bin:$home/.local/bin" \
      ${installer}/bin/claude install latest
  '';
in
pkgs.writeShellApplication {
  name = "claude";
  passthru = { inherit update; };
  runtimeInputs = [
    pkgs.procps
    pkgs.ripgrep
  ]
  ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    pkgs.bubblewrap
    pkgs.socat
  ];
  text = ''
    native="${installHome}/.local/bin/claude"
    if [[ $# == 1 && $1 == update ]]; then
      exec ${update}
    fi
    # Keep installer chatter off T3's stdout and allow a first run offline.
    if [[ ! -x $native ]] && ! ${update} >&2; then
      exec ${installer}/bin/claude "$@"
    fi
    export DISABLE_AUTOUPDATER=1 DISABLE_INSTALLATION_CHECKS=1 USE_BUILTIN_RIPGREP=0
    exec "$native" "$@"
  '';
}

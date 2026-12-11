# Runs Codex's native build, which updates itself (`codex update`), so a new
# release works without a pin bump and a deploy, like Hestia's Claude Code. The
# first run installs it with OpenAI's installer, which checks the download's
# SHA-256 against the release.
{ pkgs }:
let
  # What OpenAI's installer runs, which `codex update` also starts.
  installerPath = pkgs.lib.makeBinPath (
    with pkgs;
    [
      bash
      coreutils
      curl
      findutils
      gawk
      gnugrep
      gnused
      gnutar
      gzip
    ]
  );
  install = pkgs.writeShellApplication {
    name = "codex-install";
    text = ''
      script=$(mktemp)
      trap 'rm -f "$script"' EXIT
      curl --fail --silent --show-error --location --max-time 120 https://chatgpt.com/codex/install.sh -o "$script"
      CODEX_NON_INTERACTIVE=1 sh "$script"
    '';
  };
in
pkgs.writeShellApplication {
  name = "codex";
  text = ''
    # Off the public PATH, which has ~/.local/bin first: on phobos, a native
    # `codex` there would bypass the CLIProxyAPI wrapper. `codex update` keeps
    # it, since it reruns the installer with this environment.
    export CODEX_INSTALL_DIR="$HOME/.local/share/codex-native/bin"
    # Services start with a PATH that has no shell or curl; appended, so tools
    # a host already has still come first. With the install dir on PATH, the
    # installer (and `codex update`) leaves the read-only shell profiles alone.
    export PATH="''${PATH:+$PATH:}${installerPath}:$CODEX_INSTALL_DIR"
    native="$CODEX_INSTALL_DIR/codex"
    # T3 reads the agent's stdout, so keep the installer off it.
    [[ -x $native ]] || ${install}/bin/codex-install >&2
    exec "$native" "$@"
  '';
}

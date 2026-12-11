# Coding agent CLIs and their shell aliases.
{
  pkgs,
  lib,
  inputs,
  hostname ? "",
  isDarwin ? false,
  ...
}:
let
  claude = inputs.claude-code-nix.packages.${pkgs.stdenv.hostPlatform.system}.default;
  codex = import ../../codex-native.nix { inherit pkgs; };
  codexProfile = lib.optionalString (hostname == "tpad") " --profile hestia";
  claudeHestia = import ../../claude-proxy.nix {
    inherit pkgs claude;
  };
in
{
  home.packages = [
    claude
    codex
  ]
  ++ lib.optionals (hostname == "tpad") [ claudeHestia ]
  # NixOS/Linux only - macOS uses Homebrew
  ++ lib.optionals (!isDarwin) [
    inputs.opencode-nix.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];

  # T3 runs Codex headless, so don't count on its own update check.
  systemd.user.services.codex-update = lib.mkIf (!isDarwin) {
    Unit.Description = "Update the native Codex build";
    Service = {
      Type = "oneshot";
      ExecStart = "${codex}/bin/codex update";
    };
  };
  systemd.user.timers.codex-update = lib.mkIf (!isDarwin) {
    Unit.Description = "Update the native Codex build daily";
    Timer = {
      OnCalendar = "daily";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };
  launchd.agents.codex-update = lib.mkIf isDarwin {
    enable = true;
    config = {
      ProgramArguments = [
        "${codex}/bin/codex"
        "update"
      ];
      StartCalendarInterval = [
        {
          Hour = 12;
          Minute = 0;
        }
      ];
      ProcessType = "Background";
    };
  };

  programs.zsh.shellAliases = {
    c = "claude";
    claude-yolo = "claude --dangerously-skip-permissions";
    cco = "claude --continue";
    cres = "claude --resume";
    crew = "claude /review";
    # Shared defaults (auto mode, effort, web search) live in config.nix.
    codex = "${codex}/bin/codex${codexProfile}";
    codex-yolo = "${codex}/bin/codex --ask-for-approval never -c 'default_permissions=\":danger-full-access\"'${codexProfile}";
  };
}

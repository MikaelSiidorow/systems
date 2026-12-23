# Coding agent CLIs and their shell aliases.
{
  pkgs,
  lib,
  inputs,
  isDarwin ? false,
  ...
}:
let
  claude = import ../../claude-native.nix { inherit pkgs inputs; };
  codex = import ../../codex-native.nix { inherit pkgs; };
  # T3 runs headless, so schedule updates independently of interactive use.
  updates = {
    claude-update = [ "${claude.update}" ];
    codex-update = [
      "${codex}/bin/codex"
      "update"
    ];
  };
in
{
  home.packages = [
    claude
    codex
  ]
  # NixOS/Linux only - macOS uses Homebrew
  ++ lib.optionals (!isDarwin) [
    inputs.opencode-nix.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];

  systemd.user.services = lib.mkIf (!isDarwin) (
    lib.mapAttrs (_: command: {
      # Missed daily timers can fire before Wi-Fi reconnects on resume.
      Unit = {
        StartLimitIntervalSec = "1h";
        StartLimitBurst = 3;
      };
      Service = {
        Type = "oneshot";
        ExecStart = lib.escapeShellArgs command;
        TimeoutStartSec = "10min";
        Restart = "on-failure";
        RestartSec = "1min";
      };
    }) updates
  );
  systemd.user.timers = lib.mkIf (!isDarwin) (
    lib.mapAttrs (_: _: {
      Timer = {
        OnCalendar = "daily";
        Persistent = true;
      };
      Install.WantedBy = [ "timers.target" ];
    }) updates
  );
  launchd.agents = lib.mkIf isDarwin (
    lib.mapAttrs (_: command: {
      enable = true;
      config = {
        # The Mac's work proxy also refreshes its reported Claude version.
        ProgramArguments = lib.mkDefault command;
        StartCalendarInterval = [
          {
            Hour = 12;
            Minute = 0;
          }
        ];
        ProcessType = "Background";
      };
    }) updates
  );

  programs.zsh.shellAliases = {
    c = "claude";
    claude-yolo = "claude --dangerously-skip-permissions";
    cco = "claude --continue";
    cres = "claude --resume";
    crew = "claude /review";
    # Shared defaults (auto mode, effort, web search) live in config.nix.
    codex = "${codex}/bin/codex";
    codex-yolo = "${codex}/bin/codex --ask-for-approval never -c 'default_permissions=\":danger-full-access\"'";
  };
}

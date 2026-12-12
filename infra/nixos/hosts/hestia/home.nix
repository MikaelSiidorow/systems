# Home-manager for the main user, with the shell environment shared with the
# workstations (modules/home/core).
{
  inputs,
  pkgs,
  username,
  ...
}:
{
  imports = [ inputs.home-manager.nixosModules.home-manager ];

  programs.zsh.enable = true;
  users.users.${username}.shell = pkgs.zsh;
  # Lets zsh complete commands from system packages too.
  environment.pathsToLink = [ "/share/zsh" ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    # Move pre-existing files aside (e.g. ~/.config/gh/config.yml) instead of
    # failing activation.
    backupFileExtension = "backup";
    extraSpecialArgs = {
      inherit inputs;
      isDarwin = false;
    };
    users.${username} = {
      imports = [
        ../../../../modules/home/core
        ../../../../modules/home/agents/config.nix
      ];
      home.stateVersion = "26.05";

      # On Hestia, zsh 5.9.2 can use more than 6 GiB expanding a single
      # /nix/store/*/bin/... lookup, stalling every T3 session. Inspect each
      # parsed command before expansion. (z) keeps quoted newlines in their
      # word and emits a semicolon before the heredoc body.
      programs.zsh.envExtra = ''
        if [[ ! -o interactive && $ZSH_EXECUTION_STRING == *'/nix/store/*/'* ]]; then
          TRAPDEBUG() {
            local word in_test=0
            for word in ''${(z)ZSH_DEBUG_CMD}; do
              case $word in
                ';') break ;;
                '[[') in_test=1 ;;
                ']]') in_test=0 ;;
              esac
              if [[ $in_test == 0 && $word == '/nix/store/*/'* ]]; then
                print -u2 'Broad Nix store glob blocked on Hestia. Use command -v, nix shell, or narrow the package name.'
                exit 1
              fi
            done
          }
        fi
      '';

      # Agent traces and events go to the local Alloy queue, which forwards
      # them to the cluster with the host metrics. Content stays in the
      # host's archive; Alloy strips it before forwarding.
      agents.telemetry = {
        endpoint = "http://127.0.0.1:4318";
        host = "hestia";
        content = true;
      };
      # Full transcripts for later analysis; tpad's arrive in ~/agent-transcripts/tpad.
      agents.keepTranscripts = true;

      # Persistent sessions for SSH: `tmux new -A -s main` reattaches.
      programs.tmux = {
        enable = true;
        clock24 = true;
        historyLimit = 50000;
        mouse = true;
        terminal = "tmux-256color";
      };
    };
  };
}

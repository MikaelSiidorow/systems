{
  config,
  pkgs,
  username,
  ...
}:
let
  ares = "100.64.0.27";
  key = if config.networking.hostName == "phobos" then "id_ed25519_ares_t3" else "id_ed25519_ares";
  ssh =
    if config.networking.hostName == "hestia" then
      "${import ./hestia/ares-ssh.nix pkgs}/bin/ares-ssh"
    else
      "${pkgs.openssh}/bin/ssh";
in
{
  programs.ssh.knownHosts.ares = {
    # Hestia also jumps through ares by name to reach phobos.
    hostNames = [
      "ares"
      ares
    ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJmOZbQrUQSbvQltbDSkZxG8os/luFHg4T7qMN5Jf1iP";
  };

  # T3 rejects HTTP peer links to 100.64.x.x. Each host gets its own
  # encrypted path to Windows so phobos still works when Hestia is down.
  home-manager.users.${username}.systemd.user.services.ares-t3-tunnel = {
    Unit = {
      Description = "Forward the Windows T3 server on ares to loopback";
      StartLimitIntervalSec = 0;
    };
    Service = {
      NotifyAccess = "all";
      ExecStart = builtins.concatStringsSep " " [
        "${ssh} -NT -o BatchMode=yes -o StrictHostKeyChecking=yes"
        "-o IdentitiesOnly=yes -o IdentityAgent=none -i %h/.ssh/${key}"
        "-o ExitOnForwardFailure=yes -o ConnectTimeout=8 -o WarnWeakCrypto=no"
        "-o ServerAliveInterval=15 -o ServerAliveCountMax=3"
        "-L 127.0.0.1:13776:127.0.0.1:3776 User@${ares}"
      ];
      Restart = "always";
      RestartSec = 30;
    };
    Install.WantedBy = [ "default.target" ];
  };
}

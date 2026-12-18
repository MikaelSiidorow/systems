{
  config,
  pkgs,
  username,
  ...
}:
let
  # phobos's T3 listens on its loopback only. Tunnel it here over SSH and serve
  # it on the tailnet, so phones pair with it like with Hestia's own T3, without
  # a Windows firewall rule for phobos. Its own hostname (a headscale record for
  # Hestia's address) keeps browsers from sending Hestia's T3 session cookie to
  # phobos: cookies are scoped by hostname, not port.
  host = "phobos.vpn.miksu.app";
  localPort = 3774;
  pair = pkgs.writeShellApplication {
    name = "t3-phobos-pair";
    runtimeInputs = [
      pkgs.openssh
      pkgs.gnused
    ];
    text = ''
      # Single-quote the arguments here so phobos's zsh keeps them literal
      # (printf %q leaves a leading `=`, which zsh expands to a path).
      args=""
      if [ $# -gt 0 ]; then
        args=" ''${*@Q}"
      fi
      # shellcheck disable=SC2029
      ssh phobos "t3 pair$args" \
        | sed -n 's|^Pairing URL: http://127.0.0.1:${toString localPort}|https://${host}:${toString localPort}|p'
    '';
  };
in
{
  environment.systemPackages = [ pair ];

  # Windows's OpenSSH has port 22 on ares; phobos's sshd sits on ares's
  # loopback behind it.
  programs.ssh.extraConfig = ''
    Host phobos
      ConnectTimeout 5
      HostName 127.0.0.1
      Port 2222
      User ${username}
      ProxyJump ares
      HostKeyAlias phobos
      IdentityFile /home/${username}/.ssh/id_ed25519_ares
      IdentitiesOnly yes
  '';
  programs.ssh.knownHosts.phobos = {
    hostNames = [ "phobos" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK1HoSbMFCrVPSXlGsXHPKJK0ekhddfNP84B5sFBTlis";
  };

  # Pause retries in standby and back off in-process when offline so switches don't fail.
  systemd.services.phobos-t3-tunnel = {
    description = "Tunnel phobos's T3 Code server to Hestia";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      User = username;
      NotifyAccess = "all";
      ExecStart = builtins.concatStringsSep " " [
        "${import ./ares-ssh.nix pkgs}/bin/ares-ssh -N -o BatchMode=yes"
        "-o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3"
        "-L 127.0.0.1:${toString localPort}:127.0.0.1:${toString localPort} phobos"
      ];
      Restart = "always";
      RestartSec = 60;
    };
  };

  security.acme.certs.${host} = {
    dnsProvider = "cloudflare";
    dnsResolver = "1.1.1.1:53";
    credentialFiles.CF_DNS_API_TOKEN_FILE = config.sops.secrets.cloudflare-dns-api-token.path;
  };
  services.caddy.virtualHosts."https://${host}:${toString localPort}" = {
    useACMEHost = host;
    extraConfig = ''
      bind 100.64.0.3
      reverse_proxy 127.0.0.1:${toString localPort}
    '';
  };
  networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ localPort ];
}

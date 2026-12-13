pkgs:
# Wait inside the tunnel service, so standby neither counts as a restart
# nor holds up a systemd target. Once awake, SSH failures reach systemd.
pkgs.writeShellScript "ares-ssh" ''
  while [ -e /run/ares-port/standby ]; do
    ${pkgs.coreutils}/bin/sleep 5
  done
  exec ${pkgs.openssh}/bin/ssh "$@"
''

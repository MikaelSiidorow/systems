{ config, pkgs, ... }:
let
  # Ares keeps Wake-on-LAN armed, so its NIC holds a 10 Mbps link that blinks
  # all night. pc_plug shows whether the PC is on: off draws 0-3 W, on draws
  # 60 W or more. Open Cerberus port lan1 when the PC draws power and close it
  # after a few minutes at standby, so the light only shows while ares runs.
  # Pressing the power button raises the reading during POST, well before
  # Windows brings up the network.
  #
  # Home Assistant's "Start gaming PC" button publishes to wakeTopic. The port
  # is shut while ares is off, so open it before sending the magic packet.
  # "Shut down gaming PC" publishes to shutdownTopic and runs a clean Windows
  # shutdown over SSH; the power watcher then closes the port as usual. On
  # ares the key's authorized_keys entry forces `shutdown /s /t 0`. "RGB off"
  # publishes to rgbOffTopic and turns the GPU and board lighting off the
  # same way, with a key forced to run OpenRGB (windows/ares/ssh.dsc.yaml).
  router = "192.168.67.1";
  port = "lan1";
  onWatts = 20;
  offWatts = 10;
  offAfterSeconds = 180;
  # A router reboot or network reload brings the port back up; reassert it.
  reassertSeconds = 600;
  # The plug reports every 10-40 s. Without readings, open the port so a
  # Zigbee outage cannot leave a running ares offline.
  staleSeconds = 300;
  wakeTopic = "hestia/ares/wake";
  shutdownTopic = "hestia/ares/shutdown";
  rgbOffTopic = "hestia/ares/rgb-off";
  aresMac = "bc:fc:e7:8c:80:cf";
  # ares's tailnet address; Headscale lets Hestia reach its SSH port.
  aresTailnet = "100.64.0.27";

  aresPort = pkgs.writeShellApplication {
    name = "ares-port";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      mosquitto
      openssh
      wakeonlan
    ];
    text = ''
      applied=""
      applied_at=0
      rgb_pid=""
      low_since=""
      last_seen=$(date +%s)

      set_port() {
        if timeout 20 ssh -o BatchMode=yes -o ConnectTimeout=5 \
          -i ${config.sops.secrets.router-deploy-ssh-key.path} \
          root@${router} "ip link set ${port} $1"; then
          [ "$applied" = "$1" ] || echo "${port} $1"
          applied=$1
          applied_at=$(date +%s)
        else
          echo "failed to set ${port} $1" >&2
        fi
      }

      if [ $# -gt 0 ]; then
        set_port "$1"
        exit
      fi

      # The NIC renegotiates its standby link after the port opens, so repeat
      # the packet for a while. Clearing low_since gives the boot a full
      # offAfterSeconds before the port can close again.
      wake() {
        echo "waking ares"
        # Forget the cached state so only a successful set_port counts.
        applied=""
        for _ in 1 2 3; do
          set_port up
          [ "$applied" = up ] && break
          sleep 5
        done
        if [ "$applied" != up ]; then
          echo "not waking ares: ${port} is still down" >&2
          return
        fi
        low_since=""
        for _ in 1 2 3 4 5 6; do
          sleep 3
          wakeonlan -i 192.168.67.255 ${aresMac} >/dev/null
        done
      }

      # ares's OpenSSH lacks post-quantum key exchange; the session runs
      # inside Tailscale.
      shut_down() {
        echo "shutting ares down"
        timeout 20 ssh -o BatchMode=yes -o ConnectTimeout=5 \
          -o IdentitiesOnly=yes -o WarnWeakCrypto=no \
          -i ${config.sops.secrets.ares-shutdown-ssh-key.path} \
          User@${aresTailnet} </dev/null \
          || echo "failed to shut ares down" >&2
      }

      rgb_off() {
        echo "turning ares's RGB off"
        timeout 60 ssh -o BatchMode=yes -o ConnectTimeout=5 \
          -o IdentitiesOnly=yes -o WarnWeakCrypto=no \
          -i ${config.sops.secrets.ares-rgb-off-ssh-key.path} \
          User@${aresTailnet} </dev/null \
          || echo "failed to turn ares's RGB off" >&2
      }

      decide() {
        local now=$1 power=$2
        if [ -n "$power" ]; then
          last_seen=$now
        elif (( now - last_seen >= ${toString staleSeconds} )); then
          low_since=""
          [ "$applied" = up ] || set_port up
          return
        fi
        if [ -n "$power" ]; then
          if (( power >= ${toString onWatts} )); then
            low_since=""
            [ "$applied" = up ] || set_port up
            return
          fi
          if (( power < ${toString offWatts} )); then
            low_since=''${low_since:-$now}
          else
            low_since=""
          fi
        fi
        if [ -n "$low_since" ] && (( now - low_since >= ${toString offAfterSeconds} )); then
          if [ "$applied" != down ] || (( now - applied_at >= ${toString reassertSeconds} )); then
            set_port down
          fi
        fi
      }

      # -R skips retained messages, so a stale command cannot fire on
      # (re)subscribe. Home Assistant's buttons publish the payload PRESS.
      exec 3< <(mosquitto_sub -h 127.0.0.1 -R -v -t zigbee2mqtt/pc_plug \
        -t ${wakeTopic} -t ${shutdownTopic} -t ${rgbOffTopic})
      while true; do
        power=""
        if IFS= read -r -t 60 msg <&3; then
          case "$msg" in
            "${wakeTopic} PRESS") wake; continue ;;
            "${shutdownTopic} PRESS") shut_down; continue ;;
            # In the background, one at a time, so a stuck OpenRGB can't
            # hold up power readings or the other buttons.
            "${rgbOffTopic} PRESS")
              if [ -n "$rgb_pid" ] && kill -0 "$rgb_pid" 2>/dev/null; then
                echo "ares's RGB off is already running"
              else
                rgb_off &
                rgb_pid=$!
              fi
              continue
              ;;
            ${wakeTopic}* | ${shutdownTopic}* | ${rgbOffTopic}*) continue ;;
          esac
          power=$(jq -r '.power // empty | floor' <<<"''${msg#* }" 2>/dev/null || true)
        elif (( $? <= 128 )); then
          echo "mosquitto_sub exited" >&2
          exit 1
        fi
        decide "$(date +%s)" "$power"
      done
    '';
  };
in
{
  systemd.services.ares-port = {
    description = "Close Cerberus lan1 while ares is powered off, and wake, shut down or turn off ares's RGB";
    wantedBy = [ "multi-user.target" ];
    after = [
      "mosquitto.service"
      "network-online.target"
    ];
    # Wants, not Requires: a broker stop must not stop the watcher for good.
    # With no broker mosquitto_sub exits and Restart= retries until it is back.
    wants = [
      "mosquitto.service"
      "network-online.target"
    ];
    serviceConfig = {
      ExecStart = "${aresPort}/bin/ares-port";
      # Fail open: however the watcher stops, a running ares must not stay
      # offline.
      ExecStopPost = "${aresPort}/bin/ares-port up";
      Restart = "always";
      RestartSec = 10;
    };
  };

  sops.secrets.ares-shutdown-ssh-key.sopsFile = ../../../secrets/ares.yaml;
  sops.secrets.ares-rgb-off-ssh-key.sopsFile = ../../../secrets/ares.yaml;

  programs.ssh.knownHosts = {
    cerberus = {
      hostNames = [ router ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINs1I/wmdo31Al1vl9pvu4UbhjFKL+F4zv9SwOIFTrZV";
    };
    ares = {
      # `ares` too: the phobos tunnel jumps through it by that name.
      hostNames = [
        "ares"
        aresTailnet
      ];
      publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJmOZbQrUQSbvQltbDSkZxG8os/luFHg4T7qMN5Jf1iP";
    };
  };
}

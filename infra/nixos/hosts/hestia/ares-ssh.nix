pkgs:
# Supervise an SSH tunnel to optional peer ares (and phobos behind it).
# Standby pauses retries; when standby is absent (boot/shutdown race or stale
# power readings), transient unreachable-peer exits stay inside the service
# with backoff so switches do not fail or stall while genuine faults still exit
# non-zero and surface to systemd.
pkgs.writeShellApplication {
  name = "ares-ssh";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.gnugrep
    pkgs.openssh
    pkgs.systemdMinimal
  ];
  text = ''
    standby_file="''${ARES_SSH_STANDBY_FILE:-/run/ares-port/standby}"
    standby_poll="''${ARES_SSH_STANDBY_POLL:-5}"
    retry_initial="''${ARES_SSH_RETRY_INITIAL:-5}"
    retry_max="''${ARES_SSH_RETRY_MAX:-30}"
    ssh_bin="''${ARES_SSH_BIN:-ssh}"

    err_file="$(mktemp)"
    child_pid=""
    stopping=0

    cleanup() {
      rm -f "$err_file"
    }
    stop_child() {
      stopping=1
      if [ -n "$child_pid" ]; then
        kill -TERM "$child_pid" 2>/dev/null || true
      fi
    }
    trap cleanup EXIT
    trap stop_child TERM INT

    notify_status() {
      if [ -n "''${NOTIFY_SOCKET:-}" ]; then
        systemd-notify --status="$1" 2>/dev/null || true
      fi
    }

    sleep_interruptible() {
      local remaining="$1"
      local step
      while [ "$stopping" -eq 0 ] && [ "$remaining" -gt 0 ]; do
        if [ -e "$standby_file" ]; then
          return 0
        fi
        step="$standby_poll"
        if [ "$remaining" -lt "$step" ]; then
          step="$remaining"
        fi
        sleep "$step" &
        child_pid=$!
        wait "$child_pid" 2>/dev/null || true
        child_pid=""
        remaining=$((remaining - step))
      done
    }

    is_transient_line() {
      printf '%s\n' "$1" | grep -Eiq \
        '^ssh: connect to host .*: (connection timed out|operation timed out|connection refused|no route to host|network is unreachable|host is unreachable|network is down|connection reset by peer|software caused connection abort)$|^connection timed out during banner exchange$|^banner exchange: connection to .*: (connection timed out|operation timed out|connection refused|connection reset by peer|broken pipe)$|^connection to .* timed out$|^channel [0-9]+: open failed: connect failed: (connection refused|connection timed out|operation timed out|no route to host|network is unreachable|host is unreachable)$|^stdio forwarding failed$|^kex_exchange_identification: (connection closed by remote host|read: connection reset by peer|read: connection timed out|read: operation timed out)$|^connection closed by (remote host|unknown port [0-9]+|[^ ]+ port [0-9]+)$|^connection to .* closed by remote host\.?$|^read from remote host .*: (connection reset by peer|connection timed out|operation timed out|no route to host|network is unreachable|host is unreachable)$|^client_loop: send disconnect: (broken pipe|connection reset by peer|connection timed out|no route to host|network is unreachable|host is unreachable)$|^timeout, server .* not responding\.?$|^ssh: could not resolve hostname .*: temporary failure in name resolution$'
    }

    is_transient_ssh_error() {
      local seen=0
      local line
      while IFS= read -r line || [ -n "$line" ]; do
        line="''${line%$'\r'}"
        [ -z "$line" ] && continue
        seen=1
        if ! is_transient_line "$line"; then
          return 1
        fi
      done <"$1"
      [ "$seen" -eq 1 ]
    }

    delay="$retry_initial"
    last_state=""

    while [ "$stopping" -eq 0 ]; do
      if [ -e "$standby_file" ]; then
        if [ "$last_state" != "standby" ]; then
          echo "ares in standby; pausing retries" >&2
          last_state="standby"
        fi
        notify_status "waiting for ares (standby)"
        delay="$retry_initial"
        while [ "$stopping" -eq 0 ] && [ -e "$standby_file" ]; do
          sleep "$standby_poll" &
          child_pid=$!
          wait "$child_pid" 2>/dev/null || true
          child_pid=""
        done
        continue
      fi

      : >"$err_file"
      started_at="$(date +%s)"
      notify_status ""
      "$ssh_bin" "$@" 2>"$err_file" &
      child_pid=$!
      rc=0
      wait "$child_pid" || rc=$?

      if [ "$stopping" -ne 0 ]; then
        wait "$child_pid" 2>/dev/null || true
        child_pid=""
        exit 0
      fi
      child_pid=""

      elapsed=$(($(date +%s) - started_at))
      if [ "$elapsed" -ge 30 ]; then
        delay="$retry_initial"
        last_state=""
      fi

      summary="$(head -n 1 "$err_file" | tr -d '\r')"

      if [ "$rc" -eq 0 ]; then
        delay="$retry_initial"
        last_state=""
        notify_status "reconnecting in ''${delay}s"
        sleep_interruptible "$delay"
        continue
      fi

      if [ "$rc" -eq 255 ] && is_transient_ssh_error "$err_file"; then
        if [ -e "$standby_file" ]; then
          continue
        fi
        state="offline:$summary"
        if [ "$last_state" != "$state" ]; then
          cat "$err_file" >&2
          echo "peer unavailable; retrying in ''${delay}s" >&2
          last_state="$state"
        fi
        notify_status "peer offline (retrying in ''${delay}s): ''${summary:-exit 255}"
        sleep_interruptible "$delay"
        delay=$((delay * 2))
        if [ "$delay" -gt "$retry_max" ]; then
          delay="$retry_max"
        fi
        continue
      fi

      # Genuine fault (auth, host key, local port bind, config, or unknown exit):
      # surface to systemd so systemctl status and alerts catch it.
      cat "$err_file" >&2
      notify_status "failed (exit $rc): ''${summary:-ssh failed}"
      exit "$rc"
    done
  '';
}

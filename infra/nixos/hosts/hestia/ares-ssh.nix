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

    is_fatal_ssh_error() {
      grep -Eiq \
        'permission denied|authentication failed|too many authentication failures|no more authentication methods|host key verification failed|remote host identification has changed|offending .* key|no .* host key is known|could not request local forwarding|cannot listen to port|cannot bind|address already in use|port forwarding failed|bad configuration option|command-line line|not accessible: no such file or directory|no such identity|unprotected private key file|name or service not known' \
        "$1"
    }

    is_transient_ssh_error() {
      grep -Eiq \
        'connection timed out|operation timed out|timed out|connection refused|no route to host|network is unreachable|host is unreachable|connection reset by peer|connection closed by|broken pipe|not responding|stdio forwarding failed|kex_exchange_identification|temporary failure in name resolution' \
        "$1"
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

      if [ "$rc" -eq 255 ] && ! is_fatal_ssh_error "$err_file" && { [ -e "$standby_file" ] || is_transient_ssh_error "$err_file"; }; then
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

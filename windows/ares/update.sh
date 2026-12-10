#!/usr/bin/env bash
# The remote commands are built here on purpose.
# shellcheck disable=SC2029
# Windows security fixes for ares, only when asked, from Hestia:
#   ./update.sh           list what would be installed; changes nothing
#   ./update.sh install   make a restore point, then install only that list
# Security and critical fixes only: no drivers, previews or feature
# upgrades (power.dsc.yaml also blocks those). It never reboots.
set -euo pipefail
cd "$(dirname "$0")"

mode=${1:-list}
case "$mode" in
  list | install) ;;
  *) echo "usage: $0 [list|install]" >&2; exit 2 ;;
esac

# Windows Update won't download or install for an SSH session, so the script
# runs as a one-off SYSTEM task, in a directory of its own per run. It sits
# in User's Temp, which only User, Administrators and SYSTEM can write:
# local users can create files in a new ProgramData directory.
dir="C:\\Users\\User\\AppData\\Local\\Temp\\ares-update-$(date +%s)-$$"
task="ares-update-$$"
ssh ares "mkdir $dir"
trap 'ssh ares "schtasks /Delete /TN $task /F >nul 2>&1 & rmdir /s /q $dir"' EXIT
scp -q update.ps1 "ares:/${dir//\\//}/update.ps1"
ssh ares "schtasks /Create /TN $task /RU SYSTEM /SC ONCE /ST 00:00 /RL HIGHEST /F /TR \"powershell -NoProfile -ExecutionPolicy Bypass -File $dir\\update.ps1 -Mode $mode\" >nul && schtasks /Run /TN $task >nul"

# Searching takes a minute or two; installing can take much longer. Wait
# for the task itself to stop, up to 3 hours, then show its log.
echo "Running on ares ($mode)..."
sleep 10
for ((i = 0; i < 1080; i++)); do
  sleep 10
  # A failed query (SSH dropped) isn't the task stopping: ask again.
  status=$(ssh ares "schtasks /Query /TN $task /FO CSV /NH") || continue
  [[ $status == *'"Running"'* ]] || break
done
ssh ares "type $dir\\update.log 2>nul" | tr -d "\r" | grep -vx "==done==" || true
if ! ssh ares "type $dir\\update.log 2>nul" | tr -d "\r" | grep -qx "==done=="; then
  echo "update.ps1 didn't finish (still running or failed to start)" >&2
  exit 1
fi
result=$(ssh ares "powershell -NoProfile -Command (Get-ScheduledTaskInfo $task).LastTaskResult" | tr -d '\r')
exit "$result"

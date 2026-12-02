#!/usr/bin/env bash
# Rerun ares's winutil tweaks and toggles (winutil.json) from Hestia, without
# winutil's window. Unlike the *.dsc.yaml areas there is no drift check:
# winutil's tweaks are one-way scripts. Some also run maintenance (disk
# cleanup, temp files, a restore point) every time.
#
# To change the selection, tick it in winutil and export it (Settings →
# Export), or edit the names here; they come from winutil's
# config/tweaks.json at the pinned tag.
# The remote commands are built here on purpose.
# shellcheck disable=SC2029
set -euo pipefail
cd "$(dirname "$0")"

# A tagged release, so the same selection does the same thing next time.
tag=26.11.13
sha256=e9d05a59d564b4fbb61fcfa1a594504a0f81e8d27c787119e72a99b57ddbe66d

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/winutil.ps1" \
  "https://github.com/ChrisTitusTech/winutil/releases/download/$tag/winutil.ps1"
echo "$sha256  $tmp/winutil.ps1" | sha256sum -c --quiet

# A directory of its own per run, so overlapping runs don't clash.
dir="ares-winutil-$(date +%s)-$$"
ssh ares "mkdir $dir"
trap 'rm -rf "$tmp"; ssh ares "rmdir /s /q $dir"' EXIT
scp -q "$tmp/winutil.ps1" winutil.json "ares:$dir/"
status=0
# A file launch with -Config runs headless and exits non-zero on failure.
ssh ares "powershell -NoProfile -ExecutionPolicy Bypass -File $dir\\winutil.ps1 -Config %USERPROFILE%\\$dir\\winutil.json" \
  || status=$?
exit "$status"

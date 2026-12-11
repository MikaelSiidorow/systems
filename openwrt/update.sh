#!/usr/bin/env bash
# Update the flake inputs, then move each router whose pinned OpenWrt release
# fell out of the ImageBuilder cache to the newest cached patch release of the
# same series. ImageBuilder drops superseded patch releases, so a stale pin
# stops evaluating. Minor and major upgrades stay manual.
#
# OpenWrt republishes its package indexes in place, which breaks pinned hashes.
# Hash them here instead of waiting for the daily ImageBuilder update. Rerun this
# script on a "hash mismatch ... packages.adb".
set -euo pipefail
cd "$(dirname "$0")"

nix flake update

cache="$(nix flake archive --json | jq -r '.inputs["openwrt-imagebuilder"].path')/cache"

for firmware in */firmware.nix; do
  current=$(sed -nE 's/^  release = "([^"]+)";$/\1/p' "$firmware")
  if [ -z "$current" ]; then
    echo "$firmware: no release pin found" >&2
    exit 1
  fi
  [ -d "$cache/$current" ] && continue

  series=${current%.*}
  latest=$(find "$cache" -mindepth 1 -maxdepth 1 -type d -name "$series.*" -printf '%f\n' |
    grep -E "^${series//./\\.}\.[0-9]+$" | sort -V | tail -n 1 || true)
  if [ -z "$latest" ]; then
    echo "$firmware: OpenWrt $current is no longer cached and no $series.x release is" >&2
    exit 1
  fi
  if [ "$(printf '%s\n' "$current" "$latest" | sort -V | tail -n 1)" != "$latest" ]; then
    echo "$firmware: refusing to move OpenWrt $current back to $latest" >&2
    exit 1
  fi

  sed -i "s/^  release = \"$current\";$/  release = \"$latest\";/" "$firmware"
  echo "• $firmware: OpenWrt $current → $latest"
  echo "  https://openwrt.org/releases/$series/notes-$latest"
done

feed_urls() {
  local release arch=$2
  release=$(sed -nE 's/^  release = "([^"]+)";$/\1/p' "$1/firmware.nix")
  printf "https://downloads.openwrt.org/releases/$release/packages/$arch/%s\n" \
    sha256sums {base,luci,packages,routing,telephony}/packages.adb
}

# Collect everything first, so a failed download keeps the old hashes.
# shellcheck disable=SC2016
hashes=$({
  feed_urls archer-c6-v2 mips_24kc
  feed_urls r6220 mipsel_24kc
} | xargs -P 4 -I{} bash -c '
  set -o pipefail
  nix store prefetch-file --json "$1" | jq --arg url "$1" "{(\$url): .hash}"
' _ {} | jq -sS add)
echo "$hashes" >feed-hashes.json

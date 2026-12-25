#!/usr/bin/env bash
# The remote commands are built here on purpose.
# shellcheck disable=SC2029
# Check or apply ares's winget configuration from Hestia.
#   ./configure.sh [test|apply] [area...]
# Areas are the *.dsc.yaml files here: apps, dev, display, metrics, phobos, power, ssh, t3. With
# none, all of them. `test` only reports drift; `apply` fixes it.
set -euo pipefail
cd "$(dirname "$0")"

mode=${1:-test}
case "$mode" in
  test) verb="configure test" ;;
  apply) verb="configure" ;;
  *) echo "usage: $0 [test|apply] [area...]" >&2; exit 2 ;;
esac
shift || true
if [ $# -eq 0 ]; then
  set -- *.dsc.yaml
else
  set -- "${@/%/.dsc.yaml}"
fi

# A directory of its own per run, so overlapping runs don't clash.
dir="ares-dsc-$(date +%s)-$$"
ssh ares "mkdir $dir"
trap 'ssh ares "rmdir /s /q $dir"' EXIT
scp -q "$@" "ares:$dir/"
status=0
for f in "$@"; do
  echo "== ${f%.dsc.yaml}"
  # winget prints progress spinners and a disclaimer before the unit results;
  # drop those, but print everything when it fails before the disclaimer.
  ssh ares "winget $verb -f $dir\\$f --accept-configuration-agreements --disable-interactivity" \
    | tr -d '\r' \
    | awk '/^You are responsible/ { found = 1; next } found && NF { print } { all = all $0 "\n" } END { if (!found) printf "%s", all }' \
    || status=1
done
exit "$status"

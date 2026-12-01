#!/usr/bin/env bash
# The remote commands are built here on purpose.
# shellcheck disable=SC2029
# Check or apply ares's winget configuration from Hestia.
#   ./configure.sh [test|apply] [area...]
# Areas are the *.dsc.yaml files here: apps, phobos, power, ssh. With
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

dir='ares-dsc'
scp -q "$@" "ares:$dir/" 2>/dev/null || {
  ssh ares "mkdir $dir" && scp -q "$@" "ares:$dir/"
}
status=0
for f in "$@"; do
  echo "== ${f%.dsc.yaml}"
  # winget prints progress spinners and a disclaimer; keep the unit results.
  ssh ares "winget $verb -f $dir\\$f --accept-configuration-agreements --disable-interactivity" \
    | tr -d '\r' | sed -n '/^You are responsible/,$p' | sed '1d;/^\s*$/d' || status=1
done
ssh ares "rmdir /s /q $dir"
exit "$status"

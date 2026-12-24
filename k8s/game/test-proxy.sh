#!/usr/bin/env bash
# Run the pinned proxy with a loopback stand-in for Ares and no external network.
set -euo pipefail
cd "$(dirname "$0")"
image=$(awk '/image: .*caddy:/ {print $2}' proxy.yaml)
sed 's/100\.64\.0\.27:18080/127.0.0.1:18080/' Caddyfile |
  docker run --rm -i --network none --read-only --cap-drop ALL --user 10001:10001 \
    --memory 64m --tmpfs /data:rw,size=1m,mode=1777 --tmpfs /tmp:rw,size=1m,mode=1777 "$image" sh -eu -c '
cat > /tmp/Caddyfile
caddy run --config /tmp/Caddyfile &
url=http://127.0.0.1:8080
curl -fsS --retry 5 --retry-connrefused "$url/healthz"
status() { curl -sS -o /dev/null -w "%{http_code}" "$@"; }
test "$(status "$url/healthz")" = 204
curl -fsS "$url/" | grep -q "Practice is offline"
test "$(status "$url/room-info")" = 503
test "$(status "$url/pkg/realm_room_bg.wasm")" = 503

caddy respond --listen 127.0.0.1:18080 --body "served {http.request.uri.path} to {http.request.header.X-Forwarded-For}" &
curl -fsS --retry 5 --retry-connrefused http://127.0.0.1:18080/ >/dev/null
for path in / /room-info /room.css /ground.js /present.js /fonts/a.woff2 /pkg/realm_room_bg.wasm /pkg-gl/snippets/build/web/canvas.js /sprites/drill/0; do
    test "$(curl -fsS -H "X-Real-Ip: 100.64.0.61" "$url$path")" = "served $path to 100.64.0.61"
done
test "$(status -I "$url/pkg-gl/realm_room.js")" = 200
test "$(status -X POST "$url/room-info")" = 404
for path in /metrics /telemetry /unlisted; do
    test "$(status "$url$path")" = 404
done
echo "Game proxy passed online and offline checks."
'

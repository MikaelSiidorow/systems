# Private practice rooms

Open **https://game.miksu.app/** from a personal device on the tailnet.
Create a lobby or use an invite. Both players need tailnet access to
Olympus on TCP 443 and Ares on UDP 5000. A lobby code grants neither.

## How it works

Headscale resolves the name to Olympus (100.64.0.1). Traefik applies
the tailnet allowlist even when someone sends the hostname to its public
address. The existing `letsencrypt-dns` issuer uses DNS-01. There is no
public address record. Certificate issuance [logs the hostname publicly](https://letsencrypt.org/docs/ct-logs/).

The [game proxy](../k8s/game/) fetches the browser build and `/room-info`
from Ares over TCP 18080. The Headscale policy lets Olympus reach that
one TCP port. Personal devices already have access to Ares. The client
gets a fresh certificate pin from `/room-info` and connects directly to
100.64.0.27 on UDP 5000 over WebTransport. No gameplay passes through
the HTTPS proxy. Ares serves the game without local art or telemetry.

## Start on Ares

1. Build the Windows room server and both browser packages together in
   the same realm-sidecar checkout. The executable uses the web directory
   from its build location. The launcher expects `target/mp/release/realm-room.exe`
   and `multiplayer/web/{pkg,pkg-gl}`.
2. Stop any previous room using UDP 5000 when its players have finished.
3. In PowerShell 7 from a local Windows checkout of systems, run

   ```powershell
   .\windows\ares\start-game.ps1 -Checkout "$HOME\Documents\git\realm-sidecar"
   ```

Leave this running. Ctrl+C stops the server and its [foreground TCP forward](https://tailscale.com/docs/reference/tailscale-cli/serve).
There is no boot task. The forward points at a dedicated loopback listener
on 18080, separate from the usual development port 8080. Do not reset
Tailscale Serve, which also carries T3. After a restart, reload the page
and share a fresh invite.

If Windows Firewall needs an inbound exception, use an elevated PowerShell
once, adjusting the executable path to match. Keep it scoped to the program,
Ares's tailnet IP and tailnet sources.

```powershell
New-NetFirewallRule -Name 'RealmRoom-Tailnet' -DisplayName 'Realm Room over tailnet' `
  -Direction Inbound -Action Allow -Protocol UDP -LocalPort 5000 `
  -LocalAddress 100.64.0.27 -RemoteAddress 100.64.0.0/10 `
  -Program "$HOME\Documents\git\realm-sidecar\target\mp\release\realm-room.exe"
```

## Verification and rollback

- Before merge, run `nix develop ./infra -c make k8s-check` and
  `k8s/game/test-proxy.sh`. The latter runs an isolated Docker fixture.
- After merge, check that the normal ingress smoke test sees HTTP 403
  from the public address. Over the tailnet the homepage should show an
  offline message when Ares is down. The offline page is deliberately
  independent of Ares so other deployments can finish.
- With Ares up, check `https://game.miksu.app/room-info` from the client.
  Expect `server=100.64.0.27:5000` and a certificate pin. A 503 points to
  the Ares listener, Serve or the Olympus-to-Ares policy. If the lobby
  loads but joining fails, check UDP 5000 and browser WebTransport support.
  Confirm a second device can join, ready up and play.
- To disable hosting, stop the launcher. Remove the optional firewall
  rule with `Remove-NetFirewallRule -Name RealmRoom-Tailnet` if installed.
  To retire the route, remove the Ingress and proxy from Flux before
  removing the Kustomization, which uses the cluster's orphan policy.
  Revert the DNS record and ACL along with the route.

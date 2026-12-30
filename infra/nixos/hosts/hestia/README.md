# Hestia

Hestia is the home server at `192.168.67.170`. It joins the Headscale tailnet
and advertises the home LAN as a Tailscale subnet router. This makes devices
that cannot run Tailscale themselves, including the OpenWrt routers, reachable
without exposing management ports to the internet. It reboots automatically on
kernel oops or panic (`kernel.panic=10`, `kernel.panic_on_oops=1`) and uses the
`sp5100_tco` hardware watchdog for runtime hangs (`30s`) and the final reboot
phase (`2min`).

T3's Claude and Codex providers use Hestia's CLIProxyAPI. Terminal `claude`
uses your direct login; `claude-hestia` uses the proxy. Provider changes apply
to new sessions. `katalystd.service` runs in parallel in the shared `t3-agents`
slice (9G soft / 11G hard RAM, 1G zram swap cap, 8 cores) via
`inputs.katalyst.nixosModules.katalystd`, using the machine token in
`infra/secrets/katalyst-hestia.yaml`.

The CLIProxyAPI management dashboard is available at
<https://cliproxy.miksu.app/management.html> over the tailnet. API clients
keep using `https://hestia.vpn.miksu.app:8317`, the same proxy. Sign in
with the separate management key stored on Hestia at
`/var/lib/cli-proxy-api/management-key`; it is required for all management
requests. Caddy listens only on Hestia's tailnet address, and the proxy itself
listens on loopback. The dashboard can manage provider logins, including Claude
reauthentication.

Every hour, `cli-proxy-api-catalog.service` checks Codex's direct login and
asks the installed Claude Code CLI to resolve its model aliases without
sending a prompt. For undated model IDs, the job copies provisional
capabilities from the latest undated version in the same family. It honors
the CLI's requirement for adaptive thinking. Official entries always win.
New families and dated snapshots wait for upstream. The CLI picker
doesn't verify account access. If discovery fails, the job keeps the last
known IDs, publishes upstream changes and reports failure in the journal.
The proxy rereads the files every three hours, so a new model can take up
to four hours to appear after the CLI updates.

Saha, the agent-session console, is at <https://saha.miksu.app> over the
tailnet. Its live updates come from Hirsi's syncer on port 4868 of the same
name. The old `https://hestia.vpn.miksu.app:5183` redirects there: the syncer
accepts only the new origin. Both names are Headscale records for Hestia's
tailnet address, so they resolve only on the tailnet. `saha-service.nix` runs it from the saha flake's `services.saha`: the
ingest, the web app, and Hirsi's replicator and syncer in Podman, on Hestia's
Postgres. Caddy listens only on Hestia's tailnet address, and Saha itself
listens on loopback. Its data and Alloy's export to it are in
[docs/observability.md](../../../../docs/observability.md#saha).

### Saha issue triage in T3

After switching Hestia, register `/etc/saha/saha-mcp` once for the Hestia
T3 environment with `SAHA_URL=https://saha.miksu.app` and
`SAHA_AGENT_TOKEN_FILE=/run/secrets/saha-agent-token`. Remove the old
project entries so every project inherits that registration.

All agents using this credential can read and triage the whole Saha account.
The optional `project` filter on `saha_list` includes shared issues. Changes
apply to the whole issue. History records the shared actor as **Agent**.

Rotate `token` in the encrypted `infra/secrets/saha-agents.json` and switch
to replace the credential on both sides. A Saha pin without
`web.agentTokenFile` omits the token and MCP launcher.

## Enroll Hestia

The NixOS configuration enables `tailscaled`, IP forwarding, the Tailscale UDP
firewall port, and advertisement of `192.168.67.0/24`. Enrollment remains an
intentional one-time operation so a reusable Headscale pre-auth key does not
need to live in this repository.

After the first NixOS activation, enroll the node against the existing
Headscale control server:

```bash
sudo tailscale up \
  --login-server=https://hs.miksu.app \
  --advertise-routes=192.168.67.0/24
```

Complete the registration using the instructions printed by the command. The
node state persists in `/var/lib/tailscale`; later NixOS activations keep the
route advertisement in sync through `services.tailscale.extraSetFlags`.

## Approve the route

Hestia's route announcement does not make the subnet available by itself.
Headscale keeps advertised routes disabled until an administrator approves
them. This approval is runtime state in Headscale's database on the Hetzner VM;
it does not require an infra repository change for the initial test.

On the Headscale server, find Hestia and approve only its home-LAN route:

```bash
headscale nodes list-routes
headscale nodes approve-routes \
  --identifier <HESTIA_NODE_ID> \
  --routes 192.168.67.0/24
```

Linux clients must opt in to subnet routes once:

```bash
sudo tailscale set --accept-routes=true
```

Verify from a remote tailnet client before adding split DNS:

```bash
ping 192.168.67.170
ssh root@192.168.67.1
ssh root@192.168.67.2
```

Router SSH remains LAN-only. Tailscale traffic reaches it through Hestia with
the subnet router's default source NAT, so the OpenWrt routers need no WAN
firewall openings or return routes.

## Headscale integration

After the subnet route works, configure Headscale split DNS for `home.arpa`
through Cerberus at `192.168.67.1`. Then remote clients can use:

```text
cerberus.home.arpa
hermes.home.arpa
hestia.home.arpa
```

Keep Quad9 DoH as the global resolver; only `home.arpa` should use the split
DNS route. Restrict access to the advertised subnet with Headscale policy
grants before treating the setup as complete.

## Remote Nix builds

Hestia sends one build at a time to [Phobos](../phobos/README.md) through
the deployment SSH jump and root key. New builds wait for a busy Phobos,
even for derivations marked `preferLocalBuild`. Nix copies the results
back to Hestia. [ADR 0004](../../../../docs/adr/0004-phobos-builder.md)
explains why this gives Phobos root control over Hestia's system packages.

`nix-phobos.timer` checks the remote Nix store about once a minute. Check
`nix config show max-jobs` for the current default. Zero means remote builds,
one allows local fallback before the first successful check or after a failed
check. If Phobos goes offline mid-build, rerun the command after the next
check. To build locally immediately, use `nix build -j1 --builders ""`.
Rebuild checks and repairs need a local slot. Use `nix build --rebuild -j1`
or add `-j1` to the repair command while Phobos is online.

## OpenWrt deployment

The Cerberus and Hermes OpenWrt configurations live in this repository. Router
deployment runs from Hestia's `/etc/nixos-repo` checkout and uses the
SOPS-managed `router-deploy-ssh-key` provided by this Hestia configuration.

## OpenWrt metrics

![OpenWrt counters travel over SSH to Hestia and through Alloy to Olympus](openwrt-metrics.png)

`openwrt-metrics.timer` reads both devices every minute with the deployment
key. After switching Hestia, check `openwrt_up` in Grafana Explore for a 1
from each device. If a poll fails, check `journalctl -u openwrt-metrics`. If
the collector itself stops, its last readings stay until a reboot:
`time() - node_textfile_mtime_seconds` gives their age.

Compare `openwrt_wifi_signal_dbm` and `rate(openwrt_wifi_tx_retries_total[5m])`
with `8 * rate(openwrt_wan_receive_bytes_total[5m])` for WAN bits per second.
A reset in `openwrt_wifi_connected_seconds` suggests a reassociation. The
client label is the first 12 hex digits of SHA-256 over the lowercase,
colon-separated Wi-Fi address without a newline. A rotated address starts a
new series.

## Energy metrics

`energy-metrics.service` (`energy-metrics.nix`) subscribes read-only to
`zigbee2mqtt/pc_plug` on local Mosquitto, fetches Finnish 15-minute spot
electricity prices (`spot-hinta.fi` primary, `porssisahko.net` v2 fallback),
and exposes Prometheus metrics on `127.0.0.1:9108` for Alloy to scrape every
15 seconds (`job="energy-metrics", instance="hestia"`).

- Plug power (`energy_plug_power_watts`) and cumulative energy
  (`energy_plug_energy_kwh_total`) cover the whole machine (`host="ares"`
  includes Windows and Phobos WSL2 combined) and expire independently when
  stale (`> 300s`); `energy_plug_power_timestamp_seconds`,
  `energy_plug_energy_timestamp_seconds`, `energy_plug_last_sample_timestamp_seconds`,
  and `energy_plug_up` stay visible.
  Zigbee2MQTT excludes power and energy from the PC plug cache. The exporter
  skips the first publication after connecting in case it replays saved state.
  Consumers should split deltas when `energy_plug_session_start_seconds` changes.
- Spot prices are exposed in signed EUR/kWh (`energy_price_spot_ex_vat_eur_per_kwh`
  and `energy_price_spot_incl_vat_eur_per_kwh`) alongside
  `energy_price_interval_start_timestamp_seconds` (UTC 900s boundaries, DST-safe).
- Effective-dated tariff entries in `services.hestiaEnergyMetrics.tariffs` take
  all variable fees **excluding VAT** (`EUR/kWh`) so VAT is applied once.
  `energy_price_all_in_eur_per_kwh` is omitted (`energy_price_tariff_configured == 0`)
  until both DSO transfer and retail margin are configured.
- The same service publishes retained 15-minute prices to `hestia/energy/price`
  (with LWT availability on `hestia/energy/status`) for Home Assistant's
  `sensor.electricity_all_in_price` and `sensor.electricity_spot_price`.

## Iris dashboard

Iris, a OnePlus Nord 4 at `iris.home.arpa`, shows the dedicated `Iris`
dashboard (`http://ha.home.arpa/iris-display`, also reachable at
`/information-display/iris`) in the Home Assistant app. Set Home Assistant
Companion as Android's default Home app and select **Iris** as the device's
default dashboard in Home Assistant Profile (with Full screen and Keep screen
on enabled in the Companion app) so Home swipes and reboots land straight on
Iris. The card is `iris-dashboard.js` and `iris-dashboard.css`, wired up in
`information-display.nix`. Swipe between controls, ops (read-only) and home.

Save stations in Sonos Favorites to put them on Iris. Tap a preset below the
clock to play it on the first available speaker. To choose another speaker,
tap its name, then **Radio**. During playback, **Radio** opens the same
presets for the current speaker or group. Iris refreshes Favorites every five
minutes while awake.

After 45 seconds without a touch it fades to a dim clock. From 23:30 to 07:30,
or when both of you are out, it goes fully black. A pin or a running timer
keeps it awake. A pin ends when the night starts or everyone leaves. The page
cannot hold the screen on over plain HTTP, so turn on the app's "Keep screen
on" setting.

`ops-metrics.service` (`ops-metrics.nix`) feeds the ops slide. Every 30 seconds
it publishes one retained JSON snapshot to `hestia/ops/status`, with
availability on `hestia/ops/availability`:

- `t3`: Hestia's running threads and those waiting for an answer, read from
  T3's SQLite database. This is T3's internal schema, so a T3 update can break
  it. Threads on Phobos are not counted.
- `heavy`: `heavy status` from Phobos over SSH, skipped while ares is off.
- `host`: RAM in use and root disk use.
- `gatus`: failing endpoints from the public status page.

A source that fails is `null` (or `offline` for `heavy` when ares is off or
unreachable), and the rest still update. Follow it with
`journalctl -u ops-metrics`. Waiting thread titles, `heavy` job descriptions
and failing Gatus endpoint names are visible to every Home Assistant user.

## Ares port

`ares-port.service` keeps Cerberus port `lan1`, the gaming PC ares, shut while
the PC is off, so its Wake-on-LAN link light stays dark. It reads the PC's
power from the `pc_plug` Zigbee plug: above 20 W it opens the port, and after
three minutes below 10 W it closes it again. Home Assistant's "Start gaming PC"
button publishes to `hestia/ares/wake`; the service then opens the port and
sends ares a Wake-on-LAN packet. "Shut down gaming PC" publishes to
`hestia/ares/shutdown`, and the service shuts Windows down over SSH with the
`ares-shutdown-ssh-key` from `infra/secrets/ares.yaml`. On ares, that key's
entry in `C:\ProgramData\ssh\administrators_authorized_keys` is pinned to
`command="shutdown /s /t 0",restrict`, so it can do nothing else. "RGB off
gaming PC" works the same way: `hestia/ares/rgb-off`, the
`ares-rgb-off-ssh-key`, and an entry pinned to OpenRGB turning the GPU and
board lighting off. Follow it with `journalctl -u ares-port`.

## Backups

Hestia receives olympus's nightly restic backups ([ADR 0003](../../../../docs/adr/0003-backups-with-restic.md)).
`restic-rest-server` listens on `100.64.0.3:8000`, append-only, and keeps the
repositories in `/var/lib/restic`, capped at 50 GiB together so a runaway
client cannot fill the root filesystem. Each login reaches only the repository under
its own name. The headscale ACL lets only olympus and your own devices reach
the port.

The logins are bcrypt `htpasswd` entries in the `restic-rest-server-htpasswd`
key of `secrets/hestia.yaml`. Make olympus's with `htpasswd -nB olympus`, and
keep its password in Bitwarden. Use letters and digits only: olympus reads it
from an environment file, where quotes, `$` or spaces would break.

## Local reverse proxy

Caddy gives the two local web interfaces memorable HTTP addresses and proxies
them over loopback to their native ports:

```text
https://ha.miksu.app      -> 127.0.0.1:8123
http://ha.home.arpa      -> 127.0.0.1:8123
http://zigbee.home.arpa  -> 127.0.0.1:8080
```

The `ha.miksu.app` certificate is issued by Let's Encrypt with a Cloudflare
DNS-01 challenge. The DNS name resolves to Hestia's private LAN address, so it
works directly at home and through the advertised Headscale subnet without
making Home Assistant reachable from the public Internet. Cerberus also serves
the same private answer locally for clients using DHCP DNS.

Store a Cloudflare API token with `Zone / DNS / Edit` and `Zone / Zone / Read`
permissions scoped only to `miksu.app` in the `cloudflare-dns-api-token` key of
`secrets/hestia.yaml`. NixOS passes it to the ACME client through a systemd
credential file; it is not placed in the Nix store or Caddy configuration.

Home Assistant 2026.8 and newer stores its HTTP server configuration in
`.storage` and ignores `http:` in `configuration.yaml` after the one-time YAML
migration. Configure **Trust X-Forwarded-For** and the trusted proxy
`127.0.0.1/32` under **Settings -> System -> Network**. Confirm the trial
configuration before its five-minute rollback timer expires.

Ports 8123 and 8080 deliberately remain open during the initial rollout. Once
the proxy works from every required client, bind both upstream services to
loopback and remove those ports from the LAN firewall.

After HTTPS works, configure the Home Assistant app with
`http://ha.home.arpa` as its internal URL and `https://ha.miksu.app` as its
external URL. Keep Tailscale enabled when using the external URL away from
home. Chromecast devices on the home LAN use the public hostname with its
private address and do not need Tailscale.

## Generated files

The user timer `artifact-cleanup.timer` runs daily between 05:15 and 05:30 local
time and catches up after downtime. The Hestia NixOS configuration owns the
timer and script. It leaves checkout creation and layout to Git and T3.
It checks `~/git/graverun`, `~/git/stitchback-replay` and
`~/.t3/worktrees/*/*`. Game test outputs require a Stitchback
`project.godot`. Import and Next.js caches require `project.godot` and
`package.json` respectively. The job skips missing checkouts, checkouts in use by visible
processes, symlinks
and files Git tracks or doesn't ignore.

- After seven days, remove boss-test seed traces, Godot imports and Next.js
  cache files.
- After three days without changes in a demo-check run, remove only named
  Stitchback demo binaries and packages at the top of the run. Keep the two
  newest runs per export name, ignoring the revision suffix. There is no
  reliable success marker. Screenshots, logs, captures and worktrees stay.
- Saha's development archive is a replay source and stays outside this job.

Preview from the repository root with
`nix shell ./infra#nixosConfigurations.hestia.pkgs.python3 -c python3 -I infra/nixos/hosts/hestia/artifact_cleanup.py`.
Reported sizes count each path, so hard links can reduce the actual savings.
Inspect runs with `journalctl --user -u artifact-cleanup.service`. To pause,
run `systemctl --user mask --now artifact-cleanup.timer`. To resume, unmask
the timer and start it again.

# phobos

NixOS inside WSL2 on ares, the Windows gaming PC, with the same shell and
agent setup as Hestia. It is only up while ares runs. `claude` and `codex`
run through Hestia's CLIProxyAPI on the tailnet, so phobos has no logins of its
own.

Its sshd listens on port 2222, reachable only on ares's loopback, so Hestia
jumps through ares's Windows OpenSSH. The `phobos` alias in Hestia's
`~/.ssh/config`:

```
Host phobos
    HostName 127.0.0.1
    Port 2222
    User mikaelsiidorow
    ProxyJump ares
    HostKeyAlias phobos
    IdentityFile ~/.ssh/id_ed25519_ares
    IdentitiesOnly yes
```

Deploy from Hestia with `nix run ./infra#deploy -- -s ./infra#phobos`, which
connects as root. `-s` skips the flake check of every node; see
[docs/deploying.md](../../../../docs/deploying.md).

## Hestia recovery

From the phone's phobos terminal, run `ssh hestia` for a shell or
`ssh hestia 'free -h; cat /proc/pressure/memory'` for a quick check.
The connection uses ares's tailnet address and works independently of
Hestia's T3 server.

The phobos user and its agents have passwordless access to Hestia's normal
account. That account can administer ares and deploy as root on phobos,
even though WSL keeps Windows drives unmounted and interop disabled.

After reinstalling phobos, generate a fresh key there with
`ssh-keygen -t ed25519 -N '' -C phobos -f ~/.ssh/id_ed25519_hestia`.
Replace the phobos public key in [Hestia's config](../hestia/default.nix)
and deploy Hestia. When rotating or revoking the key, also check Hestia's
`~/.ssh/authorized_keys` for a copy added before deployment.

## Windows side

ares's [winget configuration](../../../../windows/ares/README.md) sets up
the Windows side: WSL itself, `%USERPROFILE%\.wslconfig` and a `phobos`
scheduled task.

- `.wslconfig` sets `memory=24GB` and keeps WSL's default NAT networking:
  mirrored mode lost both its loopback port forwarding and its DNS a few
  minutes after boot. NAT still forwards ares's `127.0.0.1:2222` to phobos, and
  phobos reaches the tailnet through Windows, as ares.
- The task runs `wsl.exe -d phobos -- sleep infinity` at startup as the user,
  without a login (S4U), because WSL stops an idle distribution. Its time
  limit is off; Task Scheduler's default would stop it after 72 hours.
- Changes to `wsl.conf` (interop, automount) or `.wslconfig` apply only after
  `wsl --shutdown`; then start the task again with `Start-ScheduledTask phobos`.

Dev stacks and heavy checks can run here instead of on Hestia: the user has
rootless Docker with Compose, capped at 10G, as on Hestia.

## Hirsi PostgreSQL fixtures

Disk is the default. Native Hirsi tests can opt into `/run/hirsi-pg` for
disposable clusters. All runs share one 1 GiB limit. Keep recovery tests on
disk. A running rootless Docker daemon may see a different `/run`.

Before each trial, check Windows available memory, commit headroom and
paging on ares. Allow for the entire mount, both workers and a reserve.
Defer under paging pressure. Keep sccache stopped and use Hirsi's exclusive
host lock for timing comparisons.

```bash
findmnt -rnb -M /run/hirsi-pg -o TARGET,FSTYPE,SIZE,AVAIL,OPTIONS
stat -c '%U:%G %a' /run/hirsi-pg
```

Require an exact tmpfs mount with `nodev,nosuid,noswap`, owned by the test
user with mode 0700. The parent `/run` is also tmpfs. For one check from a
Hirsi checkout with `test/pg-fixture-root` support, run

```bash
tools/host-lock shared nix develop -c env RUST_TEST_THREADS=2 \
  HIRSI_TEST_PG_TMPFS=/run/hirsi-pg tools/test-rust -p hirsi-repl-proto --test postgres
```

Check the runner log for `PostgreSQL fixtures on tmpfs`. A busy or unsafe
mount or less than 768 MiB free causes disk fallback before setup. Reject
fallback samples. To return to disk, omit `HIRSI_TEST_PG_TMPFS` or unset
it and retry. A full mount can fail a running test. Let Hirsi clean up its
own directories and check for live postmasters before removing leftovers.
Unmounting discards every run's data and leaves a root-only directory.

## Sharing Phobos

SSH and T3 sessions under the same user share one heavy slot. Wrap the
outermost foreground batch, before taking project locks such as Hirsi's.
Keep routine shell work outside it.

```sh
heavy --label hirsi -- cargo test
heavy --wait 600 -- cargo build
heavy --try -- cargo check --workspace
heavy status
```

By default the queue waits indefinitely. A busy `--try` or expired `--wait`
returns 75. Queue and run times go to stderr. Nested calls in the same scope
reuse admission. Wait for all parallel children before exiting, since the
wrapper stops leftover processes. Set total fan-out explicitly for parallel
runners. Cargo and Rayon default to four workers each and Rust tests to two
threads unless already configured.

The supervisor holds a per-user flock through teardown. A fixed systemd
scope keeps the slot busy if the supervisor dies. Ctrl-C or a delivered
hangup cancels the job. A lost connection can leave it running until the
two-hour limit (override with `--runtime SECONDS`). Check the label and
supervisor PID with `heavy status` before cancelling your own job from
another session with `kill -TERM <supervisor-pid>`. If the supervisor died,
check ownership before using `systemctl --user stop heavy-job.scope`.

The slice yields CPU and I/O to sibling slices where supported. This is
cooperative. Compare `systemd-cgtop` with `heavy status` to spot unwrapped
work. Nix daemon workers (including VM tests), Docker and shared cache
servers can run outside the scope. The pressure readings cover Linux only.
Check Windows available memory on the Home Compute dashboard before large
jobs. The wrapper doesn't reserve memory or check Windows headroom.

To exercise the installed wrapper with an idle slot, run
`timeout 35 bash infra/nixos/hosts/phobos/test-heavy.sh` from the repo root.
The test deliberately kills one supervisor to check orphan handling.

## Disk cleanup

Two daily timers catch up after ares has been off, with up to ten minutes
of jitter. Check them on phobos with `systemctl list-timers nix-gc` and
`systemctl --user list-timers docker-prune`.

- Nix collects unreachable store paths and keeps all profile generations.
- Rootless Docker trims unused build cache toward 20 GB and prunes
  dangling images with creation dates older than a week, skipping both
  steps while Hirsi holds or waits on its host lock (cache pruning can
  skew benchmarks, and reproducible images can carry old dates even when
  freshly built). Tagged images, containers, networks and volumes stay.

This frees space for reuse inside WSL. Returning space to the Windows
drive requires separate offline compaction of the virtual disk.

## GitHub

`gh` holds the GitHub login, and git uses it over HTTPS. phobos has no SSH
key for GitHub, so git rewrites `git@github.com:` and `ssh://git@github.com/`
URLs, such as private `git+ssh` flake inputs, to HTTPS.

```bash
ssh phobos 'BROWSER=false gh auth login -h github.com -p https -w --skip-ssh-key; gh auth setup-git'
```

The login exits with a `config.yml: read-only file system` error, because
home-manager owns that file, but it still saves the token in `hosts.yml`.
Check with `gh auth status`.

## T3 Code

`t3code.service` listens on phobos's loopback. There are two ways to pair:

- For the phone, ares forwards `http://100.64.0.27:3774` over the encrypted
  tailnet with Tailscale Serve. In a private terminal on phobos, run
  `t3 auth pairing create --base-url http://100.64.0.27:3774 --ttl 5m`
  and paste the one-time URL into the app. This works while ares is up even
  if Hestia is down. Claude and Codex still use Hestia's CLIProxyAPI.
- For HTTPS, Hestia's `phobos-t3-tunnel` forwards T3 over SSH and Caddy
  serves it at `https://phobos.vpn.miksu.app:3774`. Run `t3-phobos-pair`
  on Hestia.

Hestia, phobos and Windows T3 have separate projects and two-way
[environment links](../../../../windows/ares/README.md#linked-environments).
The SSH key for phobos's direct T3 tunnel to Windows is separate from the
Hestia recovery key. Projects here are cloned under `~/git` like on Hestia.

## Katalyst

`katalystd.service` runs alongside `t3code.service` on loopback port `3775`
with state in `~/.katalyst-t3`. Because phobos does not use `sops-nix`, it
loads its machine token via systemd `LoadCredential` from
`/etc/katalyst/phobos.token` (root-owned `0400`, raw token only) provisioned
over `ssh root@phobos` after enrolling the machine. Until that file exists,
`ConditionPathExists` skips starting the unit cleanly.

After provisioning `/etc/katalyst/phobos.token`, start the service as root and
register each local repository you want routed here in `~/.katalyst-t3`:

```bash
ssh root@phobos 'systemctl start katalystd'
ssh phobos 't3 project add --base-dir ~/.katalyst-t3 ~/git/<repo>'
```

## Install or reinstall

On a fresh Windows, apply ares's winget configuration and run
`wsl --install --no-distribution` once, which turns on the Virtual Machine
Platform.

The stock NixOS-WSL image has neither this user nor sshd on 2222, so deploy-rs
can't reach it. Build the image from phobos's own configuration on Hestia
instead, and import that:

```bash
nix build ./infra#nixosConfigurations.phobos.config.system.build.tarballBuilder
sudo ./result/bin/nixos-wsl-tarball-builder /tmp/phobos.wsl
scp /tmp/phobos.wsl ares:phobos.wsl
ssh ares 'wsl --import phobos C:\wsl\phobos phobos.wsl --version 2 && del phobos.wsl'
# The keep-alive task only starts at boot; start it now so phobos stays up.
ssh ares 'powershell -NoProfile -Command Start-ScheduledTask phobos'
```

A reinstall first runs `ssh ares wsl --unregister phobos`, which deletes the
distribution's disk.

Every install, first or not, generates a new SSH host key, and Hestia rejects
it until its pin is updated: replace `programs.ssh.knownHosts.phobos` in
`hestia/phobos-t3.nix` with the output of
`ssh ares wsl -d phobos -- cat /etc/ssh/ssh_host_ed25519_key.pub` and deploy
Hestia. Then log `gh` in (see GitHub), link phobos in Hestia's T3, and
re-provision `/etc/katalyst/phobos.token` plus `~/.katalyst-t3` projects (see
Katalyst).

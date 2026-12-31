# phobos

NixOS inside WSL2 on ares, the Windows gaming PC, with the same shell and
agent setup as Hestia. It is only up while ares runs. `claude` and `codex`
run through Hestia's CLIProxyAPI on the tailnet, so phobos holds no logins for
them; Antigravity (`agy`) uses its own Google login (never the proxy).

Claude Code and Codex update daily and catch up when WSL starts after a
missed run. Run `claude --version` and `codex --version` to check new sessions.
Check failures with `journalctl -u claude-update -u codex-update`. Keep the
native launchers under `~/.local/share/{claude,codex}-native` off PATH so the
commands still use the proxy.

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
- Under `[experimental]`, `autoMemoryReclaim=gradual` returns idle page
  cache to Windows incrementally. The 24 GiB ceiling stays the same.
- The task runs `wsl.exe -d phobos -- sleep infinity` at startup as the user,
  without a login (S4U), because WSL stops an idle distribution. Its time
  limit is off; Task Scheduler's default would stop it after 72 hours.
- Changes to `wsl.conf` (interop, automount) or `.wslconfig` apply only after
  draining all work and running `wsl --shutdown`. Then start the task
  again with `Start-ScheduledTask phobos`.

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

SSH and T3 sessions under the same user share three slots. Admission is
serial. Once a scope has a reservation, the next caller can probe while it
runs. Active and incoming scope and external budgets together must fit
14 GiB. A larger single request is a usage error. Wrap the
outermost foreground batch, before taking project locks such as Hirsi's.
Keep routine shell work outside it.

```sh
heavy --label hirsi -- cargo test
heavy --wait 600 --memory-gib 5 -- cargo build
heavy --try -- cargo check --workspace
heavy --short --label contracts -- node --test contracts.test.mjs
heavy --exclusive --label timing -- tools/host-lock exclusive ./benchmark
heavy status
```

By default the queue waits indefinitely for a slot and allows 120 seconds
of memory checks and retries. If the combined budget fails a valid
memory check while other jobs run, ordinary jobs retry after ten seconds
or when a reservation clears, without spending that allowance. A positive `--wait` bounds
both phases together. `--try` (or `--wait 0`) returns immediately if busy
or makes one measurement if free. Allow about eight seconds for a
measurement, capped at 18 seconds. A refusal returns 75. Use a finite
`--wait` for unattended sessions. A dropped connection that delivers no
signal can leave a live waiter in line.

Tickets normally run in registration order within each class. When older
jobs leave too little of the 14 GiB pool for the head, the first job that
fits can backfill a free slot after its own memory check. It cannot pass
an exclusive ticket. The head keeps its turn even if its probe fails.
Once it fits alongside the older jobs, backfill stops. A backfill already
in progress can still delay the head until it finishes.

If a valid Windows sample shows no paging pressure but the combined budget
exceeds available memory or the 14 GiB pool limit, the owner can let a smaller job
go first. It offers the slot to the first queued job whose budget fits
alongside active reservations, following turn order. The owner reserves
time for a fresh probe. With a finite wait,
the smaller job's runtime, probe and teardown must also fit the remaining
wait. The smaller job takes a fresh measurement.
If refused, it immediately returns the slot and keeps its place unless
it is a one-shot check or its deadline expired.

The original owner gets the next turn after each offer, including a
cancelled or failed one. The owner can make at most two offers. This limit
doesn't apply to backfill. There is no chain of offers. Missing data, stale
samples and paging never trigger one. A new `--try` cannot pass a queued job.

Use `--short` for checks that fit in 120 seconds, including project lock
wait. It takes one Windows measurement and gives up the turn on refusal.
An explicit `--runtime` can lower the cap. Budget memory as usual. The
`--focused` prebuilt-only rules are independent of scheduling.

While both classes wait, short and ordinary jobs alternate at handoff.
After an ordinary job the oldest short check goes first, then the oldest
ordinary job gets the next turn. A granted turn counts even if admission
fails. Either class can use consecutive turns while the other is empty.
Once admitted, the owner keeps its slot through teardown.
A short check can still wait for a long benchmark already in progress.

For timings, put `--exclusive` on the **outer** launcher before the project
lock, as in the Hirsi example above. Once the benchmark reaches the
front, all slots drain and it runs alone through teardown. Later jobs
cannot pass it, even via `--short` or a memory offer.
Benchmarks cannot request `--short`.
Nested calls reuse admission and cannot
change the outer mode. Check for independent Docker, Nix, VM and cache
activity throughout the measurement. Discard timings if other work overlaps.

`heavy status` shows running owners and any admission wait, then numbered
waiters. During handoff it can show a transition until the live ticket
matches the slot record. The separate systemd description records the original
supervisor, which may have exited. Only use the live slot owner for cancellation.
A suspended waiter keeps its ticket and can stall a handoff until resumed
or killed. A dead waiter's descriptor closes and the next queue scan
removes the file. Drain the old queue before upgrading. A shared lock excludes
old single-slot launchers, but they do not understand the new ticket order.

Slot wait, Windows admission and total queue time go to stderr. Run time
includes any project lock wait. Measure that delay inside the project.
Wait for all parallel children before exiting, since the
wrapper stops leftover processes. Set total fan-out explicitly for parallel
runners. Cargo and Rayon default to four workers each and Rust tests to two
threads unless already configured.

### Project timings in Saha

For a scratch build, pass the bare repository name on the outer launcher,
for example `heavy --project saha -- cargo test`. This overrides detection.
Saha matches a bare name to a full name only when the owner is unambiguous.

Without an override, the launcher uses the first directory under `~/git`,
`~/.t3/projects` or `~/.t3/worktrees`. Elsewhere under home or `/tmp` it
checks the start of `flake.nix` for a declaration such as
`description = "Saha development shell";` and uses the lowercase name.
It also recognizes a checkout staged in `source/` or `repo/`. It never
evaluates the flake. At least one flake must be present, and every
present flake must declare the same recognized name.
Use `--project` when the shell name differs from the repository.

After releasing the slot, the outer supervisor records up to 10,000 attempts
in `~/.local/state/saha-heavy/jobs.db`. Each has a completion time, project,
queue time (including Windows admission), admission time, run time and exit
code. A missing run means the job never started. A killed supervisor or a
failed local write can leave a gap. Commands, output, labels and paths stay
out of the snapshot.

Every five minutes the Phobos user timer `saha-heavy.timer` sends changed
snapshots over SSH to Hestia's `/var/lib/saha-resources/phobos-heavy.json`.
A failed transfer retries on the next tick. Check
`journalctl --user -u saha-heavy` on Phobos and the latest attempt on the
Saha project page. The page uses captured output when it has no launcher
records for the period. Queue and run times can overlap other agent work.

### Scope limits

Each supervisor holds its ticket flock through teardown. The three
systemd scopes are `heavy-job-1.scope` through `heavy-job-3.scope` under
`heavy.slice`. A scope left behind by a killed supervisor blocks new
admissions until it drains. Ctrl-C or a delivered
hangup cancels the job. A lost connection can leave it running until the
two-hour limit (override with `--runtime SECONDS`). Check the label and
supervisor PID with `heavy status` before cancelling your own job from
another session with `kill -TERM <supervisor-pid>`. If the supervisor died,
check the unit and ownership before using `systemctl --user stop heavy-job-N.scope`.

The slice yields CPU and I/O to sibling slices where supported. This is
cooperative. Compare `systemd-cgtop` with `heavy status` to spot unwrapped
work. Nix daemon workers (including VM tests), Docker and shared cache
servers can run outside the scope. Linux pressure readings are informational.

### Windows admission

The admission owner runs a fixed PowerShell probe through Hestia's SSH
connection to Ares. The Nix store launcher embeds the script. Neither SSH
hop reads command input or a checkout. Missing data, clock skew and SSH
failures block admission. Ordinary callers retry after ten seconds. Short
checks and jobs borrowing a turn give up after one failed check.

For all seven readings, Windows available RAM and free commit must each
cover the largest active or incoming Windows reserve. Both scope and
external budgets can use idle WSL memory. Subtract Phobos
usage (`MemTotal - MemAvailable`) from the minimum `VmmemWSL` working set
for RAM and private bytes for commit. Ignore negative credits and cap the
RAM credit at `MemAvailable`. Phobos must also have enough `MemAvailable`
for all scope and external budgets. This deliberately counts the full
reservation even when a running job has already used some of it.

Examples below assume an empty pool and zero reusable WSL memory.
Labels and command names never select a cheaper policy.

| Example outer batch | Flags before `--` | Required each | Scope MemoryHigh |
| --- | --- | --- | --- |
| Prebuilt, bounded verification | `--focused` | 3.5 GiB | 1.5 GiB |
| Unknown job or ordinary Cargo build | defaults | 8 GiB | 4 GiB |
| Hirsi build with a separate cache server | `--memory-gib 3 --external-gib 1` | 6 GiB | 3 GiB |
| Simulation with a measured 5 GiB peak across workers | `--memory-gib 5` | 7 GiB | 5 GiB |
| Browser gate with 4 GiB of additional Docker demand | `--external-gib 4` | 12 GiB | 4 GiB |
| 2 GiB driver and 6 GiB of Nix VM work | `--memory-gib 2 --external-gib 6` | 10 GiB | 2 GiB |

For a measured scope peak, set `--memory-gib` (whole GiB, minimum 2).
This reserves 2 GiB for Windows. If the peak is unknown, omit the flag
to keep the 4 GiB reserve. Add `--external-gib` for simultaneous demand
inside Phobos but outside the scope (default 0). This keeps the same
reserve. Count local browser children inside the scope and containerized
browsers outside it.
Include a VM's guest RAM, QEMU and concurrent builds once. For mixed
batches cover the largest overlapping demand or split phases into separate
top-level calls. Changing a nested invocation cannot resize its parent.

`--focused` is a fixed exception. A warm PostgreSQL check peaked at 342 MiB.
Allow 512 MiB for up to two workers, the entire 1 GiB fixture mount and
2 GiB for Windows. This fits 3.67 GiB available and 8.84 GiB free commit
only if every reading and the paging checks pass. Use it for an already
built binary in a prepared environment, for example
`heavy --focused -- "$prebuilt_test" --test-threads=2`.
The caller must establish the bound. The launcher cannot prevent a build
or enforce a hard cap. Keep Hirsi's separate fixture check. Its current
`tools/test-phobos` can compile before testing, so leave that launcher and
the full CI gate on normal admission. To opt in, a project launcher must
pass `--focused` at its existing outer `heavy` call for a prebuilt-only path.

The last reading must be at most two seconds old. Counter resets, sampling
gaps and more than 4 MiB paged out over the sample window block admission.
More than 64 MiB paged in blocks admission only if Windows also paged out
at least one page in that window. Page-ins alone can be mapped file reads.

### Running jobs

Only the in-scope estimate sets `MemoryHigh` on its numbered scope. The default
starts reclaim and throttling above
4 GiB charged to the scope, including descendants and file cache. A job
can exceed that threshold. The launcher leaves hard and swap limits alone.
Nested commands share the outer threshold.

`heavy status` shows the scope limits in bytes and sampled memory in MiB.
The exit summary uses the last available sample, taken about once a second.
The peak is cumulative. `anon` and `file` are snapshots. The latter includes
tmpfs pages such as Hirsi's unswappable fixtures, so it overstates reclaimable
cache when those pages are present.
`high_events` counts throttling events. A missing sample or an exit code
of 137 alone cannot establish an OOM kill. Check the kernel journal if
the scope disappeared before the last event was observed.

Docker's shared slice keeps its 8 GiB high and 10 GiB maximum. Nix daemon
workers have no added limit. Their peaks can overlap the job and belong to
other callers too. Include a 4 GiB test VM **plus** QEMU and build overhead
in the admission estimate even when Nix runs it outside the scope. Compare
scope events, elapsed time, Windows paging and disk writes before tightening
limits. Extra file cache reclaim can increase disk traffic.

Run `timeout 15 python3 infra/nixos/hosts/phobos/test_admission.py` for offline tests.
With an idle queue and headroom for three default jobs, exercise the installed wrapper
with `timeout 240 bash infra/nixos/hosts/phobos/test-heavy.sh` from the repo root.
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

## Hirsi compiler cache

Phobos provides `hirsi-sccache.service` on demand. It has no login or
boot trigger. Trusted worktrees share one private socket at
`$XDG_RUNTIME_DIR/hirsi-sccache/server.sock` and a 10 GiB disk cache in
`~/.cache/hirsi-sccache`. The server ignores personal backend settings
and disables the separate preprocessor cache. The host sets no Rust
wrapper or incremental compilation policy.

In Hirsi checkouts with fresh-worktree support, use `tools/test-phobos`.
It reserves 1 GiB outside the scope for eligible builds and can start the
service after admission. It stops the server only if it started it and
the PID is unchanged. Use `HIRSI_SCCACHE=off` for the control. Keep the
service stopped throughout PostgreSQL storage comparisons.

For manual timings, take the heavy slot before Hirsi's lock. From a
prepared Hirsi checkout on Phobos, use the measured two-worker budget
for the small PostgreSQL build only.

```bash
CARGO_BUILD_JOBS=2 heavy --exclusive --memory-gib 3 --external-gib 1 -- \
  tools/host-lock exclusive nix develop
```

Inside the locked shell, start the unit and wait for its socket before
checking `tools/with-sccache --stats`. The launcher verifies sccache
0.21.0, local read/write mode, the cache path and size, and that direct
mode is off. The following command reports memory and I/O.

```bash
systemctl --user show hirsi-sccache.service \
  -p MainPID -p MemoryCurrent -p MemoryPeak -p IOReadBytes -p IOWriteBytes
```

Reject timings if the server PID changes or other work overlaps. Stop
a manually started server with `systemctl --user stop hirsi-sccache.service`
when clients are idle, before leaving the shell. The disk cache survives.
See Hirsi's `docs/testing/README.md` for the workload and controls.

## GitHub

`gh` holds the GitHub login, and git uses it over HTTPS. phobos has no SSH
key for GitHub, so git rewrites `git@github.com:` and `ssh://git@github.com/`
URLs, such as private `git+ssh` flake inputs, to HTTPS.
Home Manager updates Git's credential helper when `gh` changes, so Nix
garbage collection can safely remove the previous version.
After deploying, remove any old GitHub and Gist helper entries from
`~/.gitconfig`. Git reads them last, so they override Home Manager.

```bash
ssh phobos 'BROWSER=false gh auth login -h github.com -p https -w --skip-ssh-key'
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

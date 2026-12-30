# ares

ares is the Windows gaming PC. Hestia wakes it and shuts it down (see
[Hestia's README](../../infra/nixos/hosts/hestia/README.md)), and it hosts
[phobos](../../infra/nixos/hosts/phobos/README.md) in WSL2.

Its setup is declared for `winget configure`, one file per area:

- [`apps.dsc.yaml`](apps.dsc.yaml): the apps, by presence only, since
  UniGetUI keeps them updated.
- [`cleanup.dsc.yaml`](cleanup.dsc.yaml) manages the [Realm compiler cache
  task](#realm-compiler-caches) even when the checkout is absent.
- [`dev.dsc.yaml`](dev.dsc.yaml): remote development on Hestia: VS Code
  with Remote-SSH, and a `hestia` SSH alias, which Zed's remote projects use
  too. It owns all of `~/.ssh/config`: add other hosts in `dev.dsc.yaml`, or
  an apply replaces them. Other extensions come from Settings Sync.
- [`metrics.dsc.yaml`](metrics.dsc.yaml) runs the `ares-metrics` task at boot
  for the [Home Compute dashboard](https://grafana.miksu.app/d/home-compute/home-compute).
  It uses built-in Windows PowerShell. From Hestia, run
  `windows/ares/configure.sh apply metrics` to install or repair it and
  `windows/ares/configure.sh test metrics` to check the script and task.
  Saha uses the same feed. The WSL, NVMe reliability/temperature, CPU frequency,
  and discrete AMD GPU (ADLX) counters are optional and never require running
  the task as administrator. Run
  `pwsh -NoProfile -File windows/ares/test-metrics.ps1` for a simulated
  collector check without starting WSL or sending data.
  See [observability](../../docs/observability.md#home-compute) for the
  data it sends and how to verify delivery.
- [`ssh.dsc.yaml`](ssh.dsc.yaml): the OpenSSH server and the keys allowed to
  log in as an administrator, including Hestia's agents, tpad, Framework, the restricted
  phobos T3 tunnel and the forced-command keys behind Home Assistant's
  "Shut down" and "RGB off" buttons. Keys not
  listed are removed. "RGB off" goes through the OpenRGB service
  (`apps.dsc.yaml`) and picks devices by name: `9070` the GPU, `B650E` the
  board. New RGB hardware needs adding there.
  Also no password logins, and SSH open to the tailnet only.
- [`phobos.dsc.yaml`](phobos.dsc.yaml): `.wslconfig`, phobos's keep-alive
  task, [direct T3 access](../../infra/nixos/hosts/phobos/README.md#t3-code)
  over Tailscale Serve, and services split into their own processes, so a crash elsewhere
  can't take WSL's network down. That's why winutil's SvcHostSplitting tweak
  is left out.
  On WSL 3.0.5, `[experimental]` with `autoMemoryReclaim=gradual`
  returns idle cache incrementally instead of the default `dropCache`.
  Leave `sparseVhd` off. This release warns that sparse disks are unsafe
  and the setting concerns new disks, not RAM. Apply with the queue drained
  and restart WSL only during an idle maintenance window.
- [`power.dsc.yaml`](power.dsc.yaml): Fast Startup off, the network card's
  Wake-on-LAN settings, the Ultimate Performance plan with no sleep on mains
  power, and automatic Windows updates off (on purpose), with no drivers
  through Windows Update and Windows pinned to 25H2. The BIOS's Wake-on-LAN
  setting is outside its reach.
- [`t3.dsc.yaml`](t3.dsc.yaml) installs T3 Code Desktop, Node.js LTS, the
  coding agent CLIs (`agy`, `claude`, `codex`), and starts the
  [native Windows server](#native-windows-t3) at boot.

Windows security fixes go in only when asked, from Hestia:
`./update.sh` lists the pending security and critical updates and changes
nothing; `./update.sh install` makes a restore point, checks that it exists,
installs only that list and leaves the reboot to you. Drivers, previews and
feature upgrades are never taken. If an update breaks Windows, boot into
safe mode or recovery and restore the "Before update.sh install" point.
It needs System Protection on for C: (`Enable-ComputerRestore C:\` after a
reinstall), and refuses to install without a restore point.

Debloating stays with Chris Titus's winutil. [`winutil.json`](winutil.json) holds
its tweaks and toggles, and `./winutil.sh` reruns them on ares from Hestia
without its window, from a pinned release. The list was read back from
ares's registry and files rather than exported, so tweaks that leave no
trace (such as Store search results) may be missing; to add one, tick it and
export from winutil's settings. Its tweaks are one-way scripts, so there is
no drift check, and each run also cleans the disk and makes a restore point.

From Hestia, check for drift without changing anything, or apply:

```bash
windows/ares/configure.sh test           # every area
windows/ares/configure.sh apply phobos   # one area
```

`test` exits non-zero on drift. `apply` changes only units that have drifted.

Roblox Player and Studio are separate apps. WinGet lists the machine-wide
Studio install as `ARP\Machine\X86\roblox-studio-admin`. The apps configuration
checks that entry and the Studio executable, keeping the existing installation
in place. If either is missing, it asks WinGet to install
`Roblox.RobloxStudio` and fails if it cannot verify the machine-wide install.

On a fresh Windows, Hestia can't reach ares yet, so start on ares itself. The
files expect an administrator account named `User`, with its profile at
`C:\Users\User`: Hestia logs in as `User`, and `phobos.dsc.yaml` writes that
profile's `.wslconfig`. In an admin PowerShell, from a copy of this directory:

```powershell
winget configure -f apps.dsc.yaml --accept-configuration-agreements  # includes Tailscale
winget configure -f ssh.dsc.yaml --accept-configuration-agreements
```

Then join the tailnet with `tailscale up --login-server=https://hs.miksu.app`
and finish the registration it prints, run `tailscale set --unattended` so it
stays connected without a Windows login, and check `tailscale ip -4`. Hestia
expects ares at `100.64.0.27`. If it changes, update the Headscale ACL,
Hestia's power controls and the T3 tunnels. Update both SSH source
restrictions too, for the tunnel key in [ssh.dsc.yaml](ssh.dsc.yaml) and
the phobos recovery key in [Hestia's configuration](../../infra/nixos/hosts/hestia/default.nix).

A reinstall also makes a new SSH host key. Update the pin in
[`ares-t3.nix`](../../infra/nixos/hosts/ares-t3.nix) to match
`C:\ProgramData\ssh\ssh_host_ed25519_key.pub` and deploy Hestia and phobos.
Reboot without signing in and check that `ssh ares` works from Hestia, then
run everything else from there.

The other way, `dev.dsc.yaml` sets up the `hestia` alias but not the key
behind it. Hestia authorizes ares's old `%USERPROFILE%\.ssh\id_ed25519` (the
`ares` key in `infra/nixos/hosts/hestia/default.nix`): restore that key, or
make a new one with `ssh-keygen -t ed25519`, replace the `ares` entry with
its public key and deploy Hestia. Then run `ssh hestia` on ares, and accept
Hestia's host key only if its fingerprint matches
`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on Hestia.

Prefer ready-made resources over `PSDscResources/Script`, and say in a
comment why when a script is needed. The ones that work in winget's
PowerShell 7 host include `PSDscResources/Service` and `Registry`,
`FileContentDsc/IniSettingsFile`, `NetworkingDsc/NetAdapterAdvancedProperty`
and `Firewall`, `ComputerManagementDsc/PowerPlan`,
`Microsoft.Windows.Developer/PowerPlanSetting` and
`Microsoft.VSCode.Dsc/VSCodeExtension`. The WindowsCapability, S4U
scheduled task and `FileContentDsc/ReplaceText` resources don't; the files
say why.

Left out: runtimes that apps pull in themselves, games managed by their
launchers, and Store apps that winget can't find. The Visual Studio Build
Tools entry doesn't pin its workloads.

## Native Windows T3

After joining the tailnet, run `windows/ares/configure.sh apply t3` from Hestia.
The `t3-ares` task starts the standalone CLI as the Windows user at boot,
without elevation or a desktop login. Tailscale Serve forwards port 3776 to
Windows loopback. Phobos keeps port 3774. The two servers have separate
projects, sessions and provider logins.

Desktop uses the boot task's server. Keep Local environment off so Desktop
doesn't start a second server against the same `~\.t3` directory. On first
use, open **Environments → Add environment** in Desktop and pair with
`http://127.0.0.1:3776` using a fresh code from PowerShell:

```powershell
& "$HOME\.local\bin\t3.cmd" auth pairing create --base-url http://127.0.0.1:3776 --ttl 5m
```

To see all three machines' threads under **Working**, also add Hestia
(`https://hestia.vpn.miksu.app:3773`) and Phobos (`http://127.0.0.1:3774`)
in Desktop. Generate a fresh code on each server. Agent links alone don't
populate the sidebar.

Both Windows binaries are upstream builds without the Nix patches. The
machine policy in `C:\Program Files\T3Code\policy.json` disables T3 product
analytics and relay tracing. Provider settings are separate. After a policy
change, close Desktop and run `windows/ares/configure.sh apply t3` when idle.
This restarts the server if it predates the policy file or didn't load it. Verify it with
`t3 policy show`, then reopen Desktop.

`t3.dsc.yaml` installs Node.js LTS (`OpenJS.NodeJS.LTS`, required on `PATH` by
T3's Antigravity sign-in) and the native coding agent CLIs via their official
self-updating installers (outside WinGet): Antigravity (`agy` in
`%LOCALAPPDATA%\agy\bin`), Claude Code (`claude` in `%USERPROFILE%\.local\bin`),
and Codex (`codex` in `%LOCALAPPDATA%\Programs\OpenAI\Codex\bin`). It also
registers the `t3-agent-updates` task (`Limited` S4U, at startup after a
1-minute delay plus every 6 hours with `StartWhenAvailable` catch-up and 3
retries on failure) running
`C:\Program Files\T3Code\update-agents.ps1`. Each CLI updates at most once per
20 hours and is skipped whenever its process is currently running so active
sessions aren't interrupted; logs live in
`%LOCALAPPDATA%\T3Code\agent-updates\update.log`. Run
`pwsh -NoProfile -File windows/ares/test-agent-updates.ps1` for a simulated
check without invoking the real updaters. Sign in to
each in a Windows terminal (`agy login`, `claude`, `codex`) or through T3 as
needed. When applying on a host whose `t3-ares` task was already running before
these `PATH` entries existed, restart `t3-ares` when idle (or reboot) so the
server inherits the updated `PATH`.
If `t3` isn't on PATH, use `& "$HOME\.local\bin\t3.cmd"`. Add each checkout,
then copy the one-time pairing URL into the phone app:

```powershell
t3 project add "$HOME\Documents\git\<repo>"
t3 auth pairing create --base-url http://100.64.0.27:3776 --ttl 5m
```

WinGet manages Desktop (`T3Tools.T3Code`). Update it with
`winget upgrade -e --id T3Tools.T3Code`. The CLI installs separately.
DSC installs 0.1.18 and keeps newer versions.
When no threads are running, update the CLI with `t3 update` and rerun
`windows/ares/configure.sh apply t3` from Hestia to point the task at the
new executable. Avoid `t3 service install`, which would add a second task
that requires an interactive login.

### Linked environments

Enable Settings → Labs → Linked environments on each server. New installs
on ares enable it by default. Each direction has its own 30-day session.
Use full access only between trusted machines. An agent sent to one can
use that machine's other links for onward work.

| From | To | Address for `t3 environment link` |
| --- | --- | --- |
| Hestia or phobos | ares | `http://127.0.0.1:13776` |
| ares or phobos | Hestia | `https://hestia.vpn.miksu.app:3773` |
| Hestia | phobos | `https://phobos.vpn.miksu.app:3774` |
| ares | phobos | `http://127.0.0.1:3774` |

T3 rejects the phone's plain HTTP tailnet IPv4 address for peer links.
On each Linux host, `systemctl --user status ares-t3-tunnel` checks the
SSH forward to Windows loopback. Before pairing, check that the tunnel
owns port 13776 with `ss -ltnp 'sport = :13776'`. A local process could
bind it while ares is offline. The return path from Windows to phobos
uses WSL's localhost forwarding. Neither path between them needs Hestia,
though phobos's proxy-backed providers still do.

Run `t3 environment list` on the source to check access and expiry. To
renew an expired link, remove that entry with `t3 environment unlink <id>`.
On Hestia, for example, pair with ares using a fresh single-use code:

```bash
ssh -T ares 't3 auth pairing create --label "Hestia to Ares" --ttl 5m --json' |
  jq -er '"http://127.0.0.1:13776 " + .credential' |
  t3 environment link --from - --access full-access
```

For phobos → ares, use a fresh code with its own label and pipe the last
step through `ssh -T phobos 't3 environment link --from - --access full-access'`.
After reinstalling phobos, run
`ssh-keygen -t ed25519 -N '' -C phobos-ares-t3 -f ~/.ssh/id_ed25519_ares_t3`
there. Replace its public key in both lists in [ssh.dsc.yaml](ssh.dsc.yaml),
preserving the restrictions, and apply the SSH configuration from Hestia.

## Realm compiler caches

From Hestia, run `windows/ares/configure.sh apply cleanup` to install or
update the script and its daily 05:30 task. Run `windows/ares/configure.sh test cleanup`
to check for drift. The task runs as the limited user and catches up after
downtime. It writes the last successful run summary to
`%LOCALAPPDATA%\RealmCacheCleanup\last-run.log`.

Run this command on Ares to preview cleanup candidates without deleting files.

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File "C:\Program Files\RealmCacheCleanup\realm-cache-cleanup.ps1"
```

Run `test-realm-cache-cleanup.ps1` alongside the YAML to test the embedded
script on fixtures. The task doesn't clone or manage a repository. It looks
for the `realm-sidecar` Cargo manifest under `Documents\git\realm-sidecar`
and skips missing or unfamiliar layouts. Only known Cargo profiles under
that checkout's `target` directory are eligible.
It skips active Rust tools, running profile executables, locked builds and
the multiplayer server release directory. After three idle days it removes
incremental compiler state. After seven it also removes compiler intermediates
in deps and examples. A subsequent build may take longer. Recordings, game
host packages, logs and final binaries stay outside the cleanup.

Check `Get-ScheduledTaskInfo realm-cache-cleanup` for the next run and result.
Use `Disable-ScheduledTask realm-cache-cleanup` to pause it and
`Enable-ScheduledTask realm-cache-cleanup` to resume.

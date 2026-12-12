# ares

ares is the Windows gaming PC. Hestia wakes it and shuts it down (see
[Hestia's README](../../infra/nixos/hosts/hestia/README.md)), and it hosts
[phobos](../../infra/nixos/hosts/phobos/README.md) in WSL2.

Its setup is declared for `winget configure`, one file per area:

- [`apps.dsc.yaml`](apps.dsc.yaml): the apps, by presence only, since
  UniGetUI keeps them updated.
- [`dev.dsc.yaml`](dev.dsc.yaml): remote development on Hestia: VS Code
  with Remote-SSH, and a `hestia` SSH alias, which Zed's remote projects use
  too. It owns all of `~/.ssh/config`: add other hosts in `dev.dsc.yaml`, or
  an apply replaces them. Other extensions come from Settings Sync.
- [`ssh.dsc.yaml`](ssh.dsc.yaml): the OpenSSH server and the keys allowed to
  log in as an administrator: Hestia's agents, tpad, and the forced-command
  keys behind Home Assistant's "Shut down" and "RGB off" buttons. Keys not
  listed are removed. "RGB off" goes through the OpenRGB service
  (`apps.dsc.yaml`) and picks devices by name: `9070` the GPU, `B650E` the
  board. New RGB hardware needs adding there.
  Also no password logins, and SSH open to the tailnet only.
- [`phobos.dsc.yaml`](phobos.dsc.yaml): `.wslconfig`, phobos's keep-alive
  task, [direct T3 access](../../infra/nixos/hosts/phobos/README.md#t3-code)
  over Tailscale Serve, and services split into their own processes, so a crash elsewhere
  can't take WSL's network down. That's why winutil's SvcHostSplitting tweak
  is left out.
- [`power.dsc.yaml`](power.dsc.yaml): Fast Startup off, the network card's
  Wake-on-LAN settings, the Ultimate Performance plan with no sleep on mains
  power, and automatic Windows updates off (on purpose), with no drivers
  through Windows Update and Windows pinned to 25H2. The BIOS's Wake-on-LAN
  setting is outside its reach.
- [`t3.dsc.yaml`](t3.dsc.yaml) runs [native Windows T3](#native-windows-t3)
  at boot for projects that need the Windows toolchain.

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
expects ares at `100.64.0.27`: Headscale's ACL
(`infra/nixos/hosts/olympus/headscale.nix`) and the shutdown button
(`infra/nixos/hosts/hestia/ares-port.nix`) name that address, so update both
if a new node got another one.

A reinstall also makes a new SSH host key, which Hestia rejects until its
pin in `ares-port.nix` (`programs.ssh.knownHosts.ares`) matches
`C:\ProgramData\ssh\ssh_host_ed25519_key.pub`; update it and deploy Hestia.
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

In a Windows terminal, install and sign in to Codex or Claude if needed.
If `t3` isn't on PATH, use `& "$HOME\.local\bin\t3.cmd"`. Add each checkout,
then copy the one-time pairing URL into the phone app:

```powershell
t3 project add "$HOME\Documents\git\<repo>"
t3 auth pairing create --base-url http://100.64.0.27:3776 --ttl 5m
```

For Hestia, enable Linked environments in T3 settings on both machines
and link the same address with a fresh pairing code. New installs enable
the setting on ares. Existing T3 settings are preserved.

Update the CLI with `t3 update`. When no threads are running, restart
`t3-ares` with `Stop-ScheduledTask t3-ares` and `Start-ScheduledTask t3-ares`
from an elevated PowerShell. Avoid `t3 service install`, which would add
a second task that requires an interactive login.

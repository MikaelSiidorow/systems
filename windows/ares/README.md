# ares

ares is the Windows gaming PC. Hestia wakes it and shuts it down (see
[Hestia's README](../../infra/nixos/hosts/hestia/README.md)), and it hosts
[phobos](../../infra/nixos/hosts/phobos/README.md) in WSL2.

[`configuration.dsc.yaml`](configuration.dsc.yaml) declares its setup for
`winget configure`:

- the apps, by presence only, since UniGetUI keeps them updated;
- OpenSSH server and the keys allowed to log in as an administrator: Hestia's
  agents, tpad, and the forced-command key behind Home Assistant's "Shut
  down" button. Keys not listed are removed;
- phobos's `.wslconfig` and keep-alive task.

Debloating stays with Chris Titus's winutil.

Check for drift from Hestia, without changing anything:

```bash
scp windows/ares/configuration.dsc.yaml ares:ares.dsc.yaml
ssh ares 'winget configure test -f ares.dsc.yaml --accept-configuration-agreements --disable-interactivity'
```

Apply it with `winget configure` instead of `winget configure test`, which
installs anything missing. Remove the copy afterwards with
`ssh ares del ares.dsc.yaml`.

Left out: runtimes that apps pull in themselves, games managed by their
launchers, and Store apps that winget can't find. The Visual Studio Build
Tools entry doesn't pin its workloads.

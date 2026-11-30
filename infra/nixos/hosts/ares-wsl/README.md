# ares-wsl

NixOS inside WSL2 on ares, the Windows gaming PC. It has no network services
of its own yet; Hestia reaches it through ares's Windows OpenSSH:

```bash
ssh ares wsl -d NixOS -- nixos-version
```

## Install or reinstall

WSL itself comes from `wsl --install --no-distribution` in an admin PowerShell
on ares. Then build the image on Hestia, copy it over and import it:

```bash
nix build ./infra#nixosConfigurations.ares-wsl.config.system.build.tarballBuilder
sudo ./result/bin/nixos-wsl-tarball-builder /tmp/nixos.wsl
scp /tmp/nixos.wsl ares:nixos.wsl
ssh ares 'wsl --import NixOS C:\wsl\nixos nixos.wsl --version 2 && del nixos.wsl'
```

A reinstall first runs `ssh ares wsl --unregister NixOS`, which deletes the
distribution's disk.

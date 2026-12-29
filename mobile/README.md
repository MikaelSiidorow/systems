# Mobile

Nix-on-Droid flake for Android devices managed alongside the rest of `systems`.

## Devices

- **Iris** (`hosts/iris/`): OnePlus Nord 4 (`CPH2663` / `avalon`) running LineageOS 24 on `iris.home.arpa` (`192.168.67.191`). Uses the shared `modules/home/core/` shell and runs `sshd` on port `8022` (key-only auth).

## Switching

From Iris (or over SSH via `ssh -p 8022 nix-on-droid@iris.home.arpa`):

```sh
nix-on-droid switch --flake 'github:MikaelSiidorow/systems?dir=mobile#iris'
```

Start the SSH daemon manually if it is not already running:

```sh
sshd-start
```

Because a running `sshd` keeps its `proot-static` process alive, after a switch that updates `proot-static` or `login-inner`, stop `sshd`, close all Nix-on-Droid sessions, and reopen the app so the new binaries are installed.

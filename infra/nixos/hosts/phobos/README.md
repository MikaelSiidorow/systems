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

Deploy from Hestia with `nix run ./infra#deploy -- ./infra#phobos`.

phobos cannot see the Windows drives or run Windows programs. Windows-only
work goes through `ssh ares`.

## Windows side

Set up by hand on ares, for now:

- WSL from `wsl --install --no-distribution`, with phobos imported from the
  NixOS-WSL release image: `wsl --import phobos C:\wsl\phobos nixos.wsl`.
- `%USERPROFILE%\.wslconfig`: `memory=24GB`. Keep WSL's default NAT networking:
  mirrored mode lost both its loopback port forwarding and its DNS a few
  minutes after boot. NAT still forwards ares's `127.0.0.1:2222` to phobos, and
  phobos reaches the tailnet through Windows, as ares.
- A `phobos` scheduled task, run at startup as the user without logging in
  (S4U), runs `wsl.exe -d phobos -- sleep infinity`. WSL stops an idle
  distribution otherwise.
- Changes to `wsl.conf` (interop, automount) apply only after
  `wsl --shutdown`; then start the task again with `Start-ScheduledTask phobos`.

## GitHub

`gh` holds the GitHub login, and git uses it over HTTPS:

```bash
ssh phobos 'BROWSER=false gh auth login -h github.com -p https -w --skip-ssh-key; gh auth setup-git'
```

The login exits with a `config.yml: read-only file system` error, because
home-manager owns that file, but it still saves the token in `hosts.yml`.
Check with `gh auth status`.

## T3 Code

`t3code.service` listens on phobos's loopback. Hestia's `phobos-t3-tunnel`
forwards it over SSH and Caddy serves it on the tailnet at
`https://hestia.vpn.miksu.app:3774`. Pair a device from Hestia with
`t3-phobos-pair`.

Hestia's T3 links phobos as an environment (Settings → Labs → Linked
environments, on both sides), so agents on Hestia can start threads here. The
link expires after 30 days; relink from Hestia's T3 settings. phobos's T3 has
its own projects, cloned under `~/git` like on Hestia.

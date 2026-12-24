# Nix Configuration

[![Workstations](https://github.com/MikaelSiidorow/systems/actions/workflows/workstations.yml/badge.svg)](https://github.com/MikaelSiidorow/systems/actions/workflows/workstations.yml)

The work Mac and Framework laptop share shell tools through Home Manager. CI builds both systems. Activation is manual.

Configured hosts:

| Host                                     | Attr                            | Platform       | Notes                                 |
| ---------------------------------------- | ------------------------------- | -------------- | ------------------------------------- |
| `mbp`                                    | `Mikael-MacBook-Pro-H7D6Q4TMVY` | aarch64-darwin | nix-darwin; attr is the LocalHostName |
| [`framework`](hosts/framework/README.md) | `framework`                     | x86_64-linux   | NixOS, Intel Core Ultra Series 3      |

Hestia's NixOS configuration lives in [`infra/`](../infra/). The routers use [`openwrt/`](../openwrt/).

## Quick Start

For the Framework, follow the [installation and recovery notes](hosts/framework/README.md). The Mac bootstrap below uses a different installer.

### macOS (fresh machine)

The flake assumes Determinate Nix (`nix.enable = false`), so the upstream installer will not work.

```bash
# 1. Install Determinate Nix
curl --proto '=https' --tlsv1.2 -sSf -L https://install.determinate.systems/nix | sh -s -- install

# 2. Install Rosetta. Colima uses it to run amd64 containers on Apple silicon.
softwareupdate --install-rosetta --agree-to-license

# 3. Set LocalHostName to match a darwinConfigurations attr.
#    darwin-rebuild reads scutil --get LocalHostName as the default target.
sudo scutil --set HostName Mikael-MacBook-Pro-H7D6Q4TMVY
sudo scutil --set LocalHostName Mikael-MacBook-Pro-H7D6Q4TMVY
sudo scutil --set ComputerName Mikael-MacBook-Pro-H7D6Q4TMVY

# 4. Clone.
git clone https://github.com/MikaelSiidorow/systems.git ~/systems
cd ~/systems/workstations

# 5. Bootstrap nix-darwin using the locked flake input. After this, `make switch` is available.
#    Succeeds without secrets; sops-nix decryption fails quietly until the age key exists.
nix run .#darwin-rebuild -- switch --flake .

# 6. Restore the SOPS age key (see "SOPS age key restore" below), then `make switch` again to decrypt.
```

If you need a different hostname, add it to `darwinHosts` (top of `flake.nix`) before switching.

Optional: append `extra-substituters = https://cache.flakehub.com` to `/etc/nix/nix.custom.conf` if you want the FlakeHub cache actually queried (Determinate marks it trusted but doesn't query it). Leave the `access-tokens` line alone.

### SOPS age key restore

The age private key at `~/.config/sops/age/keys.txt` unlocks the repo's encrypted secrets. It is intentionally not managed by Nix; it is the recovery key, backed up in Bitwarden as `sops age keys`. rbw, pinentry, and rbw's config (email, base_url, pinentry) are all managed declaratively by `home/rbw.nix`, so there is nothing to `rbw config set` by hand.

`rbw register` asks for a Bitwarden personal API key: paste the `client_id`, then `client_secret`, from the web vault under **Settings > Security > Keys > "View API Key"**. That authorizes this CLI device past Bitwarden's new-client login challenge; you still enter the master password at `rbw login`.

**macOS:** the first `make switch` succeeds without the key (sops-nix decryption runs as a launchd agent and just logs a failure to `~/Library/Logs/SopsNix/`). So switch first, then restore the key with the now-installed rbw:

```bash
mkdir -p ~/.config/sops/age && chmod 700 ~/.config/sops ~/.config/sops/age

rbw register   # client_id, then client_secret (see above)
rbw login      # master password

( umask 077
  rbw get --full "sops age keys" \
    | awk '/^AGE-SECRET-KEY-/ { print; found=1 } END { if (!found) exit 1 }' \
    > ~/.config/sops/age/keys.txt
)

make switch    # re-runs decryption; the git signing key and other secrets land now

age-keygen -y ~/.config/sops/age/keys.txt   # optional: prints only the public age recipient
```

Whenever rbw is locked or stale later: `rbw unlock`, `rbw sync`.

## Common Commands

```bash
make switch       # Build and activate
make diff         # Preview changes
make update       # Update inputs
make update-fast  # Update fast-moving app inputs
make upgrade      # Update + switch
make brew-upgrade # Explicit Homebrew update + upgrade on macOS
make check        # Validate flake
make fmt          # Format code
```

On macOS `make switch` passes `--flake .` and lets `darwin-rebuild` resolve to `darwinConfigurations.$(scutil --get LocalHostName)`. Run `make help` for the full list.

On the Framework, `make switch` calls `nixos-rebuild switch --flake .#framework`. Neither workstation needs a disk setup step during upgrades.

Homebrew packages are not upgraded during `make switch`; run `make brew-upgrade` when you want casks and brews updated.

## Source policy

The default package set is `nixpkgs` on `nixos-26.11`. Fast-moving user apps can use `nixpkgs-unstable` explicitly.

Use `make update-fast` to update app/catalog inputs without moving the default stable package set: `nixpkgs-unstable`, NUR, nix-index database, the Claude Code installer, OpenCode, and Homebrew (`nix-homebrew` plus taps; brew and cask DSL must stay in sync). Use `make update` when you want all flake inputs updated together.

## Secrets

Secrets use `sops-nix` with a single personal age recipient. The age private keys live at `~/.config/sops/age/keys.txt` on each machine and are backed up in Bitwarden as `sops age keys`: the original key, which these secrets still use, and a post-quantum one for newer files such as `infra/secrets/ci.yaml`.

Current managed secret:

- `ssh/git_signing_key` -> `~/.ssh/git_signing_key`, used for SSH commit and tag signing.
- `hf/token` -> the Home Manager sops secret directory, kept for Hugging Face access.

Git signing is declarative in `home/git.nix` and uses `mikael@siidorow.com`. The public key is written to `~/.ssh/git_signing_key.pub`; add it to GitHub as an SSH **Signing key** if it is not already present:

```bash
gh ssh-key add ~/.ssh/git_signing_key.pub --type signing --title "Mac git signing"
```

The GitHub signing key is account-level, so a new machine that decrypts the same signing key does not need a second GitHub registration.

### Claude Code and Codex updates

The shell and T3 use the same native CLIs. Framework runs daily user timers
and catches up at login after a missed run. On the Mac, launchd schedules
both updates for noon local time. New sessions pick up updates without a
system rebuild. Check with `claude --version` and `codex --version`.

Nix supplies the Claude installer and a fallback for an offline first run.
The Mac updater also refreshes the version reported by the local work proxy.

### Work Claude seats on the Mac

[`home/claude-proxy.nix`](home/claude-proxy.nix) installs CLIProxyAPI from the
pinned unstable package set and runs it as a Home Manager launchd agent. It
listens only on `127.0.0.1:8317`; management access requires a separate key and
is restricted to localhost. The control panel is disabled. It has no connection
to the personal Hestia proxy.

`server.commercial-mode` prevents the optional request-body capture middleware
from being installed, including its error-body files and temporary body spools.
Ordinary access and service error logs remain enabled. Setting only
`request-log: false` would still allow request bodies to be saved on errors.

Activate with `make switch` from `workstations/`, then sign both work seats into
the proxy, running this once for each account:

```bash
cli-proxy-api-local -claude-login
```

Complete the browser login yourself. Use a private browser window or a separate
browser profile for the second account, and select the correct work organization.
Existing Claude Code logins are not imported into the proxy.

Run `claude-local` in a terminal. In T3's local Mac environment, add a Claude
provider with **Binary path**
`/etc/profiles/per-user/mikael/bin/claude-local-direnv` and leave
**CLAUDE_CONFIG_DIR** empty. The launcher loads the client key from a private
runtime file into `ANTHROPIC_CUSTOM_HEADERS`; the key never enters Nix or T3's
saved settings. It keeps the default Claude profile and its claude.ai login, so
instructions, skills and settings remain shared with direct `claude`. Verify
claude.ai connectors in the new provider before relying on them.

New sessions use round-robin routing. Session affinity keeps a session on its
seat for up to 24 hours without activity, with subagents inheriting the parent's
seat. Quota and authentication failures can rebind it to another seat; transient
failures retain the original binding. There is no usage-aware balancer.

Configuration, the generated client and management keys, OAuth credentials and service logs live
under `~/.local/state/cli-proxy-api/`, outside the Nix store. Never commit or share
that directory. To check the service:

```bash
launchctl print gui/$(id -u)/org.nix-community.home.cli-proxy-api-local
lsof -nP -iTCP:8317 -sTCP:LISTEN
claude-local -p --tools '' -- 'Reply with exactly: proxy-ok'
```

To display both seats' quotas in T3, open **Settings → Providers → Usage providers
→ Add hub**, choose the local Mac environment, and use
`http://127.0.0.1:8317` as the URL. Copy the management key to your clipboard
without displaying it:

```bash
tr -d '\n' < "$HOME/.local/state/cli-proxy-api/management-key" | pbcopy
```

Paste it into T3's **Management key** field, save, then open **Usage → Limits**.
The key is generated once on service startup, stored with `0600` permissions,
and reused across restarts. It is separate from the inference client key and
stays out of Git and the Nix store. Existing seat logins do not need to be repeated.

Keep the existing direct Claude provider as a fallback. The separate
`~/.claude-work-b` login can also remain; the pooled provider uses the proxy's
own logins. Subscription proxying is not a guarantee of permitted account
pooling; see [Anthropic's guidance](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use).

## Migration checklist

Not managed by the flake (bring over manually):

- SSH authentication keys for GitHub pushes. The SSH signing key is managed by sops-nix.
- App logins: Slack, Teams, browser, `gh auth login`
- Browser data via Chrome sync
- VS Code settings via account sync; the binary is nix-managed
- Mutable `~/.claude/` state: `settings.json`, memories, history, plugins. `CLAUDE.md` and `statusline-command.sh` are home-managed.

## Structure

```
├── flake.nix              # Hosts, overlays, system constructors
├── Makefile               # Build commands
├── hosts/mbp/             # Mac host modules
├── hosts/framework/       # NixOS, GNOME, Plasma 6 and Disko
├── modules/darwin/
├── home/                  # Workstation home-manager: desktop apps, git, sops, dev toolchain
├── pkgs/                  # Custom packages and wrappers
└── profiles/apple/        # Configuration profiles, installed by opening them on the device
```

Shared home-manager modules live outside this flake, in `../modules/home/`:
`core/` (shell and everyday CLI tools) and `agents/` (coding agent CLIs,
skills and config). Both are imported by `home/default.nix`.

## Troubleshooting

**Nix daemon not found:**

```bash
. '/nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh'
```

## License

MIT

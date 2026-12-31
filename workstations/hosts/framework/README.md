# Framework Laptop 13 Pro

Intel Core Ultra Series 3, NixOS 26.11, GNOME and Plasma 6 on Wayland. The login is
`mikaelsiidorow`. Home Manager loads the shared shell and coding agents. No SSH key,
SOPS recovery key or previous workstation profile is needed to boot.

## Check the build

From `workstations/` on x86_64 Linux, build both outputs without activating
the system or touching a disk.

```sh
nix build --no-link .#nixosConfigurations.framework.config.system.build.{toplevel,formatMount}
```

## Install on a blank SSD

**Formatting changes the partition table and can destroy data.** This layout
uses the entire SSD. Stop if the disk is partitioned or you need to keep data.
Disconnect other storage except the installer USB.

1. Follow [Framework's NixOS guide](https://guides.frame.work/Guide/NixOS+on+the+Framework+Laptop+13+Pro/780)
   through booting the live USB. Use UEFI, disable Secure Boot and select the
   non-LTS kernel. Connect to the network. Skip the graphical installer.
2. From a virtual console, use the same Finnish layout as the boot prompt.
   Clone the whole repository so Nix can read the shared modules.

   ```sh
   sudo -i
   loadkeys fi
   export NIX_CONFIG='experimental-features = nix-command flakes'
   git clone https://github.com/MikaelSiidorow/systems.git
   cd systems/workstations
   nix build -o installer .#nixosConfigurations.framework.config.system.build.formatMount
   lsblk -o NAME,MODEL,SERIAL,SIZE,TYPE,FSTYPE,MOUNTPOINTS
   ls -l /dev/disk/by-id/nvme-*
   ```

3. Match the SSD model, serial and size. Replace the placeholder with its
   whole-disk ID. Verify the temporary link before proceeding.

   ```sh
   ln -s /dev/disk/by-id/nvme-REPLACE_WITH_VERIFIED_ID /dev/framework-install
   lsblk -o NAME,MODEL,SERIAL,SIZE,TYPE,FSTYPE,MOUNTPOINTS /dev/framework-install
   ```

4. **Only on the verified blank SSD**, run Disko and enter a new LUKS
   passphrase twice. Keep a recovery copy off the laptop. The script refuses
   disks with visible partitions, recognized signatures or an unreadable
   header. It cannot detect all data or disk faults. If it stops, inspect
   the disk before proceeding.

   ```sh
   ./installer/bin/disko-format-mount
   findmnt -R /mnt
   ```

5. Confirm the EFI partition at `/mnt/boot` and the encrypted Btrfs mounts
   at `/mnt`, `/mnt/home` and `/mnt/nix`. Restore the signing bundle to
   `/mnt/var/lib/sbctl` as root (see Secure Boot). Install, then set the local user's
   password before rebooting. The disk passphrase and login are separate.

   ```sh
   nixos-install --flake .#framework --no-root-passwd &&
     nixos-enter --root /mnt -c '/nix/var/nix/profiles/system/sw/bin/passwd mikaelsiidorow'
   ```

   Run `reboot` only after the password change succeeds.

## First boot and recovery

Remove the USB. Check disk unlock, GNOME login, `sudo -v`, Wi-Fi, sound,
brightness and lid suspend/resume. Run `systemctl --failed` and
`fwupdmgr get-devices`. The temporary disk link disappears on reboot.
Boot finds the partitions by GPT label. The default generation starts
immediately. Enter the disk passphrase at the Plymouth prompt, then sign
in to GNOME. Press Esc during the splash to see boot messages.

Clone the repository as your normal user. Run `make -C workstations switch`
for updates. If an update fails to boot, hold Space during startup and select
a previous systemd-boot generation. Rolling back a generation leaves personal
files and the disk layout unchanged.

## Secure Boot

Lanzaboote signs boot files during installation. Before the first install or
rebuild, provision the sbctl keys and GUID under `/var/lib/sbctl` as root.
Keep an off-device backup of this directory. The Framework configuration
does not generate keys, enroll them or change how you unlock the disk.

Before enabling enforcement, test a UEFI rescue USB and confirm you can retrieve the
disk passphrase and signing key backups off the laptop. Keep enforcement
off until the signed generation boots and its signatures are verified.
Follow the [Framework guidance in Lanzaboote](https://github.com/nix-community/lanzaboote/blob/v1.2.0/docs/getting-started/enable-secure-boot.md)
to preserve vendor certificates and revocations. Never select **Erase all
Secure Boot Settings**.

If enforcement blocks recovery, disable Secure Boot in firmware without
clearing keys. Hold Space to try an earlier generation or boot the rescue
USB. Skip the blank-disk installation steps.

## Try Plasma alongside GNOME

On an installed Framework, run this from the repository root to prepare
the next boot without interrupting the current desktop.

```sh
sudo nixos-rebuild boot --flake ./workstations#framework
```

Reboot once. At the GDM login screen, select your user, click the gear
before authenticating and choose **Plasma (Wayland)**. Open KRunner with
Alt+Space. Check display scaling, Wi-Fi, T3 Code, Firefox and suspend/resume.
Log out and choose **GNOME** from the same menu to switch back. Locking
the screen keeps the current session.

Plasma starts with an empty session and enables Do Not Disturb during screen
sharing. At login, the Framework applies Breeze Dark, a purple accent and the
dark GNOME wallpaper. The internal display uses 150% scaling and automatic
variable refresh rate. Both desktops
use the order in `favorites.nix` for Super+1 through Super+4. Plasma uses
a slim top panel with a clock and system tray. Super+Space opens Vicinae
and either Super alone or Super+W opens the window overview. Super+T opens
a new Ghostty window. Alt+§ cycles through windows of the current app.
The touchpad uses natural scrolling and stays active while typing for games.
Changing the panel layout in Nix and running `switch`
replaces the live Plasma panel. Other switches leave it alone. When Plasma
is closed, the layout applies at the next Plasma login.

T3 uses GNOME Keyring in both sessions. After switching keyring settings,
reboot and log in with your password. Start T3 from the app menu once
to refresh the `t3code://` handler before opening links. If linked
environments disappear, check that GNOME Keyring owns
`org.freedesktop.secrets` before pairing again.

Both sessions share your home directory. In Plasma, Super+V opens Klipper.
It keeps up to 50 copied items, including images, for the current session.
Selecting text alone skips history. Apps can clear the clipboard, but older
copies may remain in history. Vicinae's one-hour limit does not apply.

To remove Plasma, return to GNOME
and repeat the boot command from the GNOME-only branch. Reboot to apply
the change. Personal settings remain on disk.

Plasma can write GTK appearance settings that carry over to GNOME.
To restore GNOME defaults for the affected keys, run these commands
in GNOME. Skip any key you customized.

```sh
gsettings reset org.gnome.desktop.interface icon-theme
gsettings reset org.gnome.desktop.interface cursor-theme
gsettings reset org.gnome.desktop.interface font-name
gsettings reset org.gnome.desktop.interface monospace-font-name
gsettings reset org.gnome.desktop.wm.preferences button-layout
```

## GNOME desktop and browser

The built-in display defaults to 150% at 2880×1920 and 120 Hz when used
alone. Settings → Displays can override this for your account.

Press Super+1 for T3 Code, Super+2 for Firefox, Super+3 for Ghostty or
Super+4 for Vesktop. Launch Steam and itch.io from the app launcher.
These shortcuts focus the app or launch it if closed. Super+T opens a new
Ghostty window. Apps using `xdg-terminal-exec` open Ghostty too. GNOME
Console stays available for Files.

For Madlands sign-in, keep the game open while the browser redirects to
`madlands://`. The handler expects a single Madlands AppImage in itch's
default `~/.config/itch/apps/madlands` directory.

Home Manager installs Vinegar from stable Nixpkgs for Roblox Studio and
Sober from Flathub via nix-flatpak for playing Roblox. Run
`flatpak update --user org.vinegarhq.Sober` to update Sober.

Super opens the GNOME overview. Super+Space toggles Vicinae, Super+S opens
Quick Settings and Super+M opens notifications. After the first switch,
log out and back in to load the Vicinae extension.

Super+V opens Vicinae clipboard history. Vicinae stores copies on disk and
expires untagged entries after one hour. It skips recognized passwords, but
copies from browser extensions can still include secrets.

Print Screen opens Flameshot. Allow screen capture if GNOME prompts.
GNOME uses a purple accent and the Blobs wallpaper. Ghostty uses
Carbonfox. Both use their default fonts. Battery percentage and idle dimming stay
enabled with manual brightness. Firefox is the system default for web links. If a
previous browser choice overrides it, pick Firefox under Settings → Apps →
Default Apps.

Select **bitwarden.eu** when signing in to the Firefox extension. The
terminal client `rbw` is configured for the same region and signs in
separately. Run `rbw register` and `rbw login` only if you need CLI access.
Switching the Framework does not require the SOPS recovery key.

## Git signing

Git signing and GitHub authentication use separate SSH keys.
If you're missing either personal age identity, run `nix develop -c bash`
from the repository root, then restore both from Bitwarden. This checks
the recipients against `.sops.yaml` and replaces `keys.txt` only if it
contains just the original identity.

```bash
(
  set -euo pipefail
  umask 077
  rbw unlock
  rbw sync
  dir=~/.config/sops/age
  mkdir -p "$dir"
  tmp=$(mktemp "$dir/keys.XXXXXX")
  trap 'rm -f "$tmp"' EXIT
  rbw get --full "sops age keys" |
    awk '/^AGE-SECRET-KEY-(PQ-)?1/ { sub(/\r$/, ""); print }' > "$tmp"
  expected=$(awk '$2 == "&mikael" || $2 == "&mikael_pq" { print $3; n++ }
                  END { if (n != 2) exit 1 }' .sops.yaml | sort)
  actual=$(age-keygen -y "$tmp" | sort)
  [[ "$actual" == "$expected" ]] || { echo "Personal recipients do not match" >&2; exit 1; }
  if [[ -e "$dir/keys.txt" ]]; then
    [[ -f "$dir/keys.txt" && ! -L "$dir/keys.txt" ]] || exit 1
    grep '^AGE-SECRET-KEY-1' "$tmp" | cmp -s "$dir/keys.txt" - ||
      { echo "Keeping existing keys.txt" >&2; exit 1; }
    mv -T "$tmp" "$dir/keys.txt"
  else
    ln -T "$tmp" "$dir/keys.txt"
  fi
  systemctl --user restart sops-nix
)
```

Check with `git verify-commit HEAD` after the first signed commit.

## Local development

Enroll a finger under Settings → System → Users and test with Super+L.
The fingerprint service restarts after suspend so the Goodix reader can
accept scans again. Keep the disk passphrase for boot. Use your login password after boot to
unlock the GNOME keyring if prompted.

Use a separate SSH key for GitHub and the tailnet hosts. If you already
have the Framework's `~/.ssh/id_ecdsa` key pair, keep it. Otherwise create
one as your normal user and set a passphrase when prompted.

```sh
ssh-keygen -t ecdsa -b 521 -f ~/.ssh/id_ecdsa -C framework
```

Choose `id_ecdsa.pub` when GitHub CLI offers to upload a key. Reserve
`git_signing_key.pub` for signing. A new key also needs authorization on
each tailnet host. If you cloned over HTTPS, change the remote after
verifying SSH.

```sh
gh auth login --web --git-protocol ssh
git ls-remote git@github.com:MikaelSiidorow/systems.git HEAD
git remote set-url origin git@github.com:MikaelSiidorow/systems.git
codex login
```

Open T3 Code, add the local systems checkout and choose Codex.
Ask it to run `hostname` and check for `framework`. Claude Code, OpenCode
and Antigravity CLI (`agy`) are also installed. Sign in to Antigravity under
**Settings → Providers** on the local device. T3 uses a separate profile
from the terminal CLI. No SSH server or remote agent service is required.

Node, pnpm, Python and uv are on PATH. Use the project's dev shell for other
toolchains. For projects with a trusted `.envrc`, run `direnv allow` after
review and select `codex-direnv`, `claude-direnv` or `antigravity` as the provider executable
in T3 to load that environment.

## SSH over the tailnet

Use `ssh hestia`, `ssh olympus`, `ssh ares` or `ssh phobos` after the target
has authorized the Framework public key. Olympus uses root and Ares uses
the Windows account User. Phobos runs inside Ares and uses it as a jump host.
The private key stays on the Framework.

## Open Hestia's T3 sessions

Join the private network once on the Framework. Open the registration URL
and follow the Headscale instructions for your personal account.

```sh
sudo tailscale up --login-server=https://hs.miksu.app
```

After registration, check that the laptop can reach Hestia's T3 server.

```sh
curl -fsS -o /dev/null -w '%{http_code}\n' https://hestia.vpn.miksu.app:3773/
```

On HTTP 200, run `t3-hestia-pair --ttl 5m` in a terminal on Hestia.
Paste the private URL into **Add environment** in T3 Desktop on the Framework.
Keep the link out of chat and logs. Existing sessions still run on Hestia.

## Backlog

- Pair the iPhone with the Framework's T3 environment over Tailscale only.
  Use a short-lived QR code displayed locally.
- Add an optional way to keep agents running on AC power with the lid closed.
  Keep the session locked and the display off. Restore normal suspend behavior
  on unplug or timeout. Test unplugging with the lid already closed and
  confirm that agents remain reachable from the phone while locked.

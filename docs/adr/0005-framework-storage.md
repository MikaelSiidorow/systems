# Use one encrypted Btrfs filesystem on the Framework

- Status: proposed
- Date: 2026-12-19

## Context

The laptop needs to protect personal files if lost. We don't yet know how
much space builds and personal files will need or whether we'll use hibernation.

## Decision

Keep the EFI partition unencrypted for systemd-boot. Put the rest of the
SSD in one LUKS2 container. Separate Btrfs subvolumes for `/`, `/home` and
`/nix` share free space and let us exclude the Nix store from future snapshots.

Use zram for swap. Start with suspend and leave disk swap unconfigured.

## Consequences

The [installer](../../workstations/hosts/framework/README.md) requires a
blank SSD and a passphrase at boot. Keep a recovery copy off the laptop.
Encryption leaves the boot files exposed to tampering. Hibernation would
require persistent swap and a tested resume configuration.

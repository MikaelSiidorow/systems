# Trust Phobos to build Hestia's system packages

- Status: accepted
- Date: 2026-12-12

## Context

Packaging T3's pnpm dependencies saturated Hestia's disk while it was
serving T3, Home Assistant and PostgreSQL. Phobos has spare capacity but
only runs while the Windows host Ares is on.

## Decision

Queue builds on Phobos while its Nix store responds. Allow one local job
when the probe fails. Development and system builds share Hestia's store.

We accept the [security exception in PR #479](https://github.com/MikaelSiidorow/systems/pull/479#discussion_r4900662204).
For system builds, we trust Phobos root and Ares administrators as much as
Hestia root. This includes agents that can use the recovery login from
Phobos to access Hestia's normal account and its Phobos deploy key.

## Consequences

The pinned SSH keys authenticate the builder. Nix accepts its unsigned
outputs, even for a clean checkout, and sends it build inputs.

Disabling the builder stops new transfers. Existing outputs can still be
reused. If Phobos is compromised, isolate it and recover Hestia from a
known-good system and store. Rebuild suspect paths on trusted hardware
before activating them. Checking hashes against the local store database
alone cannot establish what the builder originally produced.

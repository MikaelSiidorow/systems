# Trust Phobos to build Hestia's system packages

- Status: proposed
- Date: 2026-12-12

## Context

Packaging T3's pnpm dependencies saturated Hestia's disk while it was
serving T3, Home Assistant and PostgreSQL. Phobos has spare capacity but
only runs while the Windows host Ares is on.

## Decision

Queue builds on Phobos while its Nix store responds. Allow one local job
when the probe fails. Development and system builds share Hestia's store.

## Consequences

Treat root on Phobos and administrators of Ares as trusted to supply code
that runs as root on Hestia. This includes anyone who can use the Phobos
deploy key in Hestia's normal account, including agents with shell access.
The pinned SSH keys authenticate the builder. Nix accepts its unsigned
outputs, even for a clean checkout, and sends it build inputs.

Disabling the builder stops new transfers. Existing outputs can still be
reused. If Phobos is compromised, isolate it and recover Hestia from a
known-good system and store. Rebuild suspect paths on trusted hardware
before activating them. Checking hashes against the local store database
alone cannot establish what the builder originally produced.

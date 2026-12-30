# Decisions and effects

Trace one operation from accepted input through the decision to the visible result. Locate the owner of the state and the point after which a retry would repeat a real effect.

## Who can settle the operation?

Let the rule borrow only what it needs. Where several outcomes matter, return a closed decision and let one owner apply it. Use private fields or distinct types when a specific swap, invalid construction or stale handle would otherwise compile.

Consuming a non-copyable, non-cloneable handle prevents a second use of that value. Rust still permits a caller to drop it. Check the error return, early exit or cancellation path that could strand the obligation. A required return value cannot force the caller to invoke the decision function.

For example, a rejected commit may return the handle so a producer can retry with a smaller tail. A rejected middle part raises a different question. Can the producer accidentally commit an incomplete sequence? Check what the contract permits and what the caller retains before making refusal permanent.

## Which effects belong here?

Pass time, random choices or I/O results explicitly where they influence a decision. Keep the actual clock, writes and sends with the adapter that owns them. Prefer a value or narrow parameter over a new service abstraction. Check the target's enabled dependencies and imports before claiming isolation. Safe Rust and `no_std` alone do not establish purity.

For replay, list which effects should repeat, which should be suppressed and which must converge. A telemetry replay may intentionally write database rows while leaving the archive and counts unchanged on retry. A game correction may recompute motion while playing a confirmed sound only once. Check identities and ordering at the boundary where duplication would be visible.

Keep wire and storage compatibility, dependency policy and lint exceptions local to the project. If an existing rule needs enforcement, show the violating case and a legitimate use that must still work before widening a gate.

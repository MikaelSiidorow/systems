---
name: strict-rust
description: Design, change or review Rust code where ownership, retries, recovery, ordering or external effects determine correctness. Skip routine Rust edits and unrelated lint cleanup.
---

# Strict Rust

Name the observable rule at stake and the smallest plausible change that would break it. Check the caller, existing tests and repository contract before tightening behavior. If a concern is speculative, leave it out of the change.

Follow only the relevant paths.

- For ownership, cancellation, retries, persistence or replay, read [Decisions and effects](references/decisions.md).
- For a regression, concurrency check, proposed gate or overlapping tests, read [Choosing evidence](references/evidence.md).

When a repository already defines the test layers or lint policy, use those definitions. Prefer an existing type, boundary or test that already owns the rule. Add machinery only when you can identify a mistake it would prevent. Preserve documented recovery paths. If the intended outcome is genuinely unclear, surface the competing interpretations before changing it.

In a review or read-only task, describe the smallest decisive check without making changes. In implementation, verify the affected behavior and follow the repository's required gates. Report what the compiler rules out, what was observed and what remains unchecked. Keep the report proportional to the change.

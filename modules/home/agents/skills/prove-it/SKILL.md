---
name: prove-it
description: Verify and fix a branch for "prove it", "review this branch" or "review rounds". Use "council" for all three reviewers.
---

# Prove it

## 1. Scope

State the intended outcome and what's out of scope. Fetch the requested base, else the PR base or remote default. Review from its merge-base with HEAD through the working tree, including relevant untracked files. Record the base, candidate and checks already run.

Leave unrelated edits untouched. If they could affect verification, run checks and reviews in a clean worktree with only the scoped changes.

For the same change, carry forward the evidence and review count across callers and wake-ups. Recheck only claims affected by a fix or rebase.

## 2. Verify locally

Start with the weakest evidence for a behaviour that matters. Run covering checks. For a bug, reproduce it and watch the same case pass after the smallest fix. Exercise runtime changes in the app. For PRs, capture the visual in the `one-pager` skill's `PR.md` during verification.

Follow the repo's testing policy. Keep a regression test when it protects meaningful behaviour that existing checks miss and justifies its maintenance cost. Prefer extending existing coverage. After recording the evidence, remove any temporary reproductions you created.

Stop when no practical gap remains, a pass adds no evidence or you've made **three local passes**. Record anything that needs CI, deployment or another environment.

## 3. Challenge the evidence

If round one already ran, go to step 4. **Council** selects all three, even for prose-only edits. Honour explicit reviewer choices.

Classify agent instructions by their effect. By default, prose-only edits (even typos) get Neon alone. Skip other trivial edits with passing checks. Otherwise combine all matching rows below.

| Reviewer | When | Question |
| --- | --- | --- |
| GPT-6.3 Astra | Behaviour, infrastructure and substantive code | Which caller or invariant breaks? Which claim lacks evidence? |
| Claude Opus 5.6 | Alongside Astra for architecture, complex implementations, security, auth, secrets, data integrity or irreversible operations | What fails under concurrency, partial failure or misuse? Which trust boundary or data guarantee is at risk? |
| Gemini 4 Neon | Substantial writing or a clarity pass | What could a user or maintainer misunderstand? Which assumption or complexity could we remove? |

If a reviewer is unavailable or fails, continue with the others. Use a substitute only if the user requested one. Record each missed review as a gap except for the default prose-only pass, which needs only a note.

Run the selected reviewers in parallel as **one round**, each at **high** effort. In T3, resolve models with `orchestrator_capabilities` and set `target.options` using Codex's `reasoningEffort`, Claude's `effort` or Antigravity's `thought_level`. Start a fresh `delegate_task` per reviewer (role `review`, fresh request ID). Elsewhere use a read-only reviewer on the selected model.

Give each reviewer a self-contained, read-only brief with the checkout path, base, candidate, uncommitted paths, intent, exclusions, evidence, gaps and their question. Tell them to report only, without edits, posts or further delegation. Keep other reviewers' findings out of briefs and follow-ups. Hold the candidate fixed for the round, then consolidate overlapping findings.

Include these instructions in each review brief.

- Identify the affected caller or reader, expected and actual outcomes, and a failing check or reproduction. If running it is unsafe or impractical, give a precise source trace.
- Flag unnecessary code, guards or abstractions and redundant or brittle tests.
- Justify each requested test with a realistic regression that existing checks miss.

No findings is a valid result.

## 4. Resolve and stop

Verify findings yourself. Settle disagreements with a reproduction, source trace or decisive test. Fix demonstrated failures within scope, run missing checks and narrow overclaims. A credible path to serious harm matters even when rare. Drop speculative edge cases and optional polish. Rerun affected checks after each fix.

If review fixes substantially grow the diff, reassess the original goal and simplify before another round.

**Default.** Routine fixes end with local verification. Run a second and final round only if a fix changes a security or data boundary, irreversible operation or concurrent state transition. Send just the fix and original concern to the relevant reviewer. Resolve any confirmed failure locally and report remaining risk.

**Extended review.** Only on explicit request, repeat the focused review against the user's goal or score target. Agree on the rubric before scoring. Stop at the target, the user's round limit or the first round without progress, whichever comes first. Report any shortfall. A score never overrides a material gap.

Use `confidence` on the final candidate. Include reviewers that ran or failed, rounds used and any material fixes or gaps. Leave publication to the caller.

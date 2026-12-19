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

If round one already ran, go to step 4. Explicit requests override the defaults below. **Council** selects all three.

For docs-only changes, even a typo, ask Neon once. If unavailable, record the skip and finish with local checks. Skip review for other trivial edits with passing checks.

| Reviewer | When | Question |
| --- | --- | --- |
| GPT-6.3 Astra | Behaviour, infrastructure and other substantive code changes | Which real caller breaks, or which claim does the evidence miss? |
| Claude Fable 5.2 | Alongside Astra for security, auth, secrets or irreversible data changes, or on request | Which trust boundary or data guarantee can fail? |
| Gemini 4 Neon | Substantial writing or an explicit clarity pass | What could a reader misunderstand or act on incorrectly? |

If Fable is out of quota, skip Claude even on a council. Opus 5.5 may stand in only for security questions, including auth and secrets. Record skips and fallbacks. Count unavailable or failed reviews as gaps, except for the optional docs pass.

Run the selected reviewers in parallel as **one round**, each at **high** effort. In T3, resolve models with `orchestrator_capabilities` and set `target.options` using Codex's `reasoningEffort`, Claude's `effort` or Antigravity's `thought_level`. Start a fresh `delegate_task` per reviewer (role `review`, fresh request ID). Elsewhere use a read-only reviewer on the selected model.

Give each reviewer a self-contained, read-only brief with the checkout path, base, candidate, uncommitted paths, intent, exclusions, evidence, gaps and their question. Tell them to report only, without edits, posts or further delegation. Investigate findings as reviewers finish. Keep the candidate unchanged until the round completes, then consolidate overlapping findings before editing.

Ask for the affected caller or reader and the expected and actual outcomes. Prefer a failing check or reproduction. Where a run would be unsafe or impractical, require a precise source trace. Ask reviewers what code, guards or abstractions they would delete or simplify while preserving required behaviour. Have them flag redundant or brittle tests. For each test they request, have them name the realistic regression and explain why existing checks miss it. No findings is a valid result.

## 4. Resolve and stop

Verify findings yourself. Fix demonstrated failures within scope, run missing checks and narrow overclaims. A credible path to serious harm matters even when rare. Drop speculative edge cases and optional polish. Rerun affected checks after each fix.

If the combined review fixes substantially increase the diff, reassess the whole change against the original goal. Simplify first. Ask the user about the growth only if the necessary fix expands the agreed scope or requires a design decision.

**Default.** Routine fixes end with local verification. Run a second and final round only if a fix changes a security or data boundary, irreversible operation or concurrent state transition. Send just the fix and original concern to the relevant reviewer. Resolve any confirmed failure locally and report remaining risk.

**Extended review.** Only on explicit request, repeat the focused review against the user's goal or score target. Agree on the rubric before scoring. Stop at the target, the user's round limit or the first round without progress, whichever comes first. Report any shortfall. A score never overrides a material gap.

Use `confidence` on the final candidate. Include reviewers that ran or failed, rounds used and any material fixes or gaps. Leave publication to the caller.

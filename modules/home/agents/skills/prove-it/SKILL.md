---
name: prove-it
description: Verify and fix a branch for "prove it", "review this branch" or "review rounds". Use "council" for all three reviewers.
---

# Prove it

## 1. Scope

State the intended outcome and what's out of scope. Fetch the requested base, else the PR base or remote default. Review from its merge-base with HEAD through the working tree, including relevant untracked files. Leave unrelated edits untouched. Record the base, candidate and checks already run.

For the same change, carry forward the evidence and review count across callers and wake-ups. Recheck only claims affected by a fix or rebase.

## 2. Verify locally

Start with the weakest evidence for a behaviour that matters. Run covering checks. For a bug, reproduce it and watch the same case pass after the smallest fix. Add a focused regression test where coverage is missing. Exercise runtime changes in the app. For PRs, capture the visual in the `one-pager` skill's `PR.md` during verification.

Stop when no practical gap remains, a pass adds no evidence or you've made **three local passes**. Record anything that needs CI, deployment or another environment.

## 3. Challenge the evidence

If round one already ran, go to step 4. Skip review for trivial edits with passing checks unless requested. Select reviewers by task, or all three for **council**. Honour the user's model choices and skips.

| Reviewer | When | Question |
| --- | --- | --- |
| GPT-6.3 Astra | Behaviour, infrastructure and other substantive code changes | Which real caller breaks, or which claim does the evidence miss? |
| Claude Fable 5.2 | Alongside Astra for security, auth, secrets or irreversible data changes, or on request | Which trust boundary or data guarantee can fail? |
| Gemini 4 Neon | Substantial writing or an explicit clarity pass | What could a reader misunderstand or act on incorrectly? |

If Fable is out of quota, skip Claude even on a council. Opus 5.5 may stand in only for security questions, including auth and secrets. Record skips and fallbacks. Count unavailable or failed reviews as gaps.

Run the selected reviewers in parallel as **one round**, each at **high** effort. In T3, resolve models with `orchestrator_capabilities` and set `target.options` using Codex's `reasoningEffort`, Claude's `effort` or Antigravity's `thought_level`. Start a fresh `delegate_task` per reviewer (role `review`, fresh request ID). Elsewhere use a read-only reviewer on the selected model.

Give each reviewer a self-contained, read-only brief with the checkout path, base, candidate, uncommitted paths, intent, exclusions, evidence, gaps and their question. Tell them to report only, without edits, posts or further delegation. Keep the diff unchanged while they read it.

Ask for the affected caller or reader and the expected and actual outcomes. Prefer a failing check or reproduction. Where a run would be unsafe or impractical, require a precise source trace. No findings is a valid result.

## 4. Resolve and stop

Verify findings yourself. Fix demonstrated failures within scope, run missing checks and narrow overclaims. A credible path to serious harm matters even when rare. Drop speculative edge cases and optional polish. Rerun affected checks after each fix.

Routine fixes end with local verification. **Round two is the last** and only applies if the fix changes a security or data boundary, irreversible operation or concurrent state transition. Send just the fix and original concern to the relevant reviewer. Resolve any confirmed failure locally and report remaining risk.

Use `confidence` on the final candidate. Include reviewers that ran or failed, rounds used and any material fixes or gaps. Leave publication to the caller.

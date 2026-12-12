---
name: prove-it
description: Verify and fix a branch when asked to "prove it", "review this branch" or run "review rounds". Use "council" for all three reviewers.
---

# Prove it

## 1. Scope

State the intended outcome and what's out of scope. Fetch the requested base, else the PR base or remote default. Review from its merge-base with HEAD through the working tree, including relevant untracked files. Leave unrelated edits untouched. Record the base, candidate and checks already run.

Reuse proof for the same change. After fixes, rebases or CI feedback, refresh only affected claims. Carry the review count across callers and wake-ups. If the first round already ran, go straight from verification to step 4.

## 2. Verify locally

Start with the weakest evidence for a behaviour that matters. Run covering checks. For a bug, reproduce it and watch the same case pass after the smallest fix. Add a focused regression test where coverage is missing. Exercise runtime changes in the app. For PRs, capture the visual in the `one-pager` skill's `PR.md` while doing this.

Stop when no practical gap remains, a pass adds no evidence or you've made **three local passes**. Record anything that needs CI, deployment or another environment.

## 3. Challenge the evidence

Skip independent review for trivial edits with passing checks unless requested. Otherwise select the relevant reviewers once. A requested **council** runs all three in parallel.

| Reviewer | When | Question |
| --- | --- | --- |
| GPT-6.3 Astra (high) | Behaviour, infrastructure and other substantive code changes | Which real caller breaks, or which claim does the evidence miss? |
| Claude Fable 5.2 (high) | Alongside Astra for security, auth, secrets or irreversible data changes, or on request | Which trust boundary or data guarantee can fail? |
| Gemini 4 Neon (high) | Substantial writing or an explicit clarity pass | What could a reader misunderstand or act on incorrectly? |

Honour the user's model choices and skips. In T3, resolve models with `orchestrator_capabilities`. Set `high` in `target.options` using Codex's `reasoningEffort`, Claude's `effort` or Antigravity's `thought_level`. Start a fresh `delegate_task` per reviewer (role `review`, fresh request ID). Elsewhere use a read-only reviewer on the selected model.

If Fable is out of quota, skip Claude and continue with the other reviewers, even for a council. Only a security review (including auth or secrets) may use Opus 5.5 as a fallback, limited to the security questions. Report skips and fallbacks. Count unavailable or failed reviews as gaps.

Give each reviewer a self-contained, read-only brief with the checkout path, base, candidate, uncommitted paths, intent, exclusions, evidence, gaps and their question. Tell them to report only, without edits, posts or further delegation. Keep the diff unchanged while they read it.

Ask for the affected caller or reader and the expected and actual outcomes. Prefer a failing check or reproduction. Where a run would be unsafe or impractical, require a precise source trace. No findings is a valid result.

## 4. Resolve and stop

Verify findings yourself. Fix demonstrated failures within scope, run missing checks and narrow overclaims. A credible path to serious harm matters even when rare. Drop speculative edge cases and optional polish. Rerun affected checks after each fix.

**One review round by default, two maximum.** Parallel reviewers count as one round. Only a fix that changes a security or data boundary, irreversible operation or concurrent state transition warrants a second round. Send only the fix and the original concern to the relevant reviewer. Routine fixes end with local verification. If risk remains at the cap, report it.

Use `confidence` on the final candidate. Include reviewers that ran or failed, rounds used and any material fixes or gaps. Leave publication to the caller.

---
name: full-stop
description: Take the work end to end to a green PR ready for review, without merging. Use when the user says "full stop", even as a closing "Full stop."
---

# Full stop

The user is not watching; they read your final message later. Own the work from its current state to a ready, green PR, and decide routine calls yourself.

"full stop" grants, for this task only:

- pushing and `--force-with-lease` on the task's branches, its stack included, marking the PR ready, requesting the reviewers the repo's docs name;
- the test methods `prove-it` needs (running the app, browser, simulators, screenshots), even where repo docs say to ask first. Rules on *how* to test still apply; harness approval prompts still apply.

Never merge, enable auto-merge, enter a merge queue or push to the default branch. If auto-merge is already on, turn it off and say so.

## Steps

1. **Finish the change** with the smallest change that works. On the default branch, branch first.
2. **Verify** with `prove-it` against the PR target. Commit the scoped changes and fixes. Carry the proof, review count and verdict forward.
3. **Draft PR**. Use `file-pr` to open or update the PR with that proof. Handle existing comments with `address-review`.
4. **Draft hold**, only when the user asked to keep it a draft. Run `babysit-pr` until draft checks pass. Report **ready for your read** with ready-only checks deferred, or **blocked** if the verdict is **Not yet**. End the turn. Continue on approval. If the diff changes, repeat the hold.
5. **Ready**. `rebase` if behind, refresh affected proof and the verdict, honour any draft hold, then mark ready and request the reviewers the repo names.
6. **Bots and CI**. Run `babysit-pr` until green.
7. **Gate, then hand off** (see Gate and Report).

End the turn only at the draft hold's hand-off; anywhere else, ending the turn while something is pending stops the work. In T3, `babysit-pr`'s watch wakes you.

## Gate

**Not yet** blocks opening a PR unless the user explicitly requested a draft. It always blocks marking ready and merging. Resolve the gap or report the blocker.

On the latest HEAD, require **Ship** or **Ship with caveats**, current PR proof and media, green required checks, completed bot reviews with every finding fixed or dismissed with a reason, no human requesting changes and an up-to-date, mergeable branch.

## Asking

Ask only when you cannot continue alone: you cannot prove the change, the gate cannot pass and you cannot fix it, the next step is outside the grant (production, deleting data, anything outside the repo, closing or force-pushing another PR), or the goal is ambiguous in a way that changes the result. Decide the rest and list those decisions in the report.

Use the harness's question tool (`AskUserQuestion`, `request_user_input`) with the PR link, the blocker and options, your pick first; a question in a plain message goes unseen. If there is no tool or no answer, take the safe path and lead the final message with the question.

## Report

Call `unwatch_pull_request` first. Use `one-pager` for a single PR handoff. Keep the following details compact and fold long review histories behind a summary.

- title, link, final HEAD, and the verdict: **ready for your read**, **ready**, **waiting on approval** or **blocked** and why;
- size (`+/-` lines, files) and the PR's Risk line;
- the `confidence` verdict, evidence the visual leaves out, any scope changes and remaining gaps;
- reviewers and rounds used, material fixes, and any pending, skipped or stale reviews;
- the decisions you made, and the open `- [ ]` items the user owns.

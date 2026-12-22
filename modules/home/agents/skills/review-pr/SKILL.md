---
name: review-pr
description: 'Review someone else''s PR for me: is it safe to merge, does it do what it claims, what needs my eyes. Use when the user says "review this PR" or "review #123".'
---

# Review PR

Prepare the user's review; the decision stays theirs. Never submit, approve or request changes.

Use Astra and Opus by default, even for prose-only PRs. Add Neon for an explicit `council` request. Honour explicit reviewer choices.

Use the `prove-it` skill’s “Challenge the evidence” section only for model versions, reviewer briefs and running one independent, parallel round at high effort. Report every missed review as a gap. Substitute only on request.

Verify and grade findings yourself (**blocker** / **should** / **nit**). Grade what bots and other reviewers already said instead of repeating it. Skip style.

## Judge, in this order

1. **Safe to merge**: what breaks if it is wrong and who it hits (data, auth, money, public API, infra, migrations, permissions, secrets).
2. **Reversible**: plain revert, revert plus cleanup (migrations, backfills, sent messages, published artifacts), or one-way. The less reversible, the higher the bar.
3. **Does what it claims**: description and ticket against the diff. Do the tests fail without the change, or only exercise mocks?
4. **Scope**: unrelated changes, drive-by refactors, new dependencies, helpers that duplicate existing ones.
5. **Shape**: a much simpler way, in one line, only if there is one.

## Proof

Start from what the author says they verified. List the gaps as tests you can run and tests that need a human (UX feel, real devices, production-like data). Run the cheap ones in a separate worktree.

## Draft

A handful of inline comments at most, blockers and shoulds with file:line, each starting with 🤖. Run them through `unslop`. Post them as a **pending** review: `gh api repos/{owner}/{repo}/pulls/<n>/reviews` with `commit_id` (head SHA) and `comments`, but no `body` and no `event`. If the user already has a pending review there, keep the comments in chat.

## Report in chat

Recommendation (approve / approve with comments / request changes) and why; risk and reversibility in a line each; claims verified or not, with what you ran; **needs your eyes** (product or UX calls, domain knowledge, anything unverified) or "skim is enough"; unrelated changes; the inline comments; anything worth testing by hand.

End with the review body for the user to paste, in a fenced `markdown` block: two short paragraphs in their voice that add only what the PR and ticket don't already say. Open with a short verdict ("Looks good!", "Approving, looks safe: …", "Good stuff! 🚀") and at most one thing you verified; when requesting changes, say what breaks and who it hits. The 🤖 paragraph says what is left and whether it blocks, plus any follow-up ticket idea:

```markdown
Looks good! Both new tests fail on main. 💎

🤖 One should inline, not blocking: an existing account still gets the welcome email again. Two fresh reviews found nothing else blocking.
```

```markdown
Requesting changes: the new CSV export skips the team check, so anyone signed in can download another team's member list by changing the id in the URL.

🤖 There's a fix inline, plus one should on a test for a foreign team id. Nothing has shipped yet, so landing the fix before merge is enough.
```

---
name: catch-up
description: Give a read-only briefing on one thread when the user says "catch me up" or "catch up" on it.
---

# Catch up

Use the current thread unless the user names another. A catch-up authorizes reading only. Leave files, branches, PRs, issues, processes and thread state untouched.

1. Recover the goal, the user's latest decisions and where work stopped. For a planning or investigation thread, identify the open question.
2. Check what still holds. Inspect relevant local work, including uncommitted changes. Where applicable, check the live PR, reviews, CI, linked issue and changes on the target branch that might have superseded the work. Flag anything you couldn't verify.
3. Lead with **continue**, **rework**, **drop** or **done** and the evidence that matters most. In a few lines, explain the goal, what changed and what's left. End with one recommended next step or say why none is needed.

Default to a short text briefing. Use `one-pager` inline when a visual makes the current state, dependencies or decision easier to grasp. Give one briefing using existing evidence and media only. Skip recordings and file exports.

---
name: full-send
description: Take the work end to end to a merged PR. Use when the user says "full send", even as a closing "Full send."
---

# Full send

Follow `full-stop` through its gate, including `prove-it` and the final confidence verdict. "full send" adds permission to merge this PR. Keep the draft hold only if the user asked for a draft. At the gate, merge instead of handing off.

## Merge

- `git fetch`, then re-check the gate on the latest HEAD. If a base commit since the last green run touches the PR's files, `rebase` and run `babysit-pr` again.
- Preserve an existing queue entry for the verified HEAD. If the target branch requires a merge queue, enqueue the PR unless already queued.
- For a direct merge, use the method the repo's docs name, else the only one the repo allows (`gh api repos/{owner}/{repo}` → `allow_*_merge`), else `--squash`. Admin bypass only where the docs allow it.
- With a merge queue or auto-merge, stay until GitHub reports the PR merged.
- Remove the local worktree and branch.

## Land

Watch every run on the merge commit until it finishes, deploy workflows included (`gh run list -c <sha>`, `gh run watch <id> --exit-status`). If one fails because of this PR, stop and ask before reverting.

## Report

Use the Report section of `full-stop` once, with **merged** as the verdict after merge. Include the merge commit and the result of each run on it in the same one-pager.

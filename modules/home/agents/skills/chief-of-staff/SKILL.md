---
name: chief-of-staff
description: What is blocked on me across my agent threads, my open PRs and the reviews others want from me. Use when the user says "what needs me", "morning PRs" or "PR status", or a scheduled run says "tick".
---

# Chief of staff

Who is waiting on me, most urgent first. A **brief** (asked for) is the whole picture; a **tick** (scheduled) is only what changed since the last one, and a _quiet tick_ is the single line "Nothing new."

```sh
cos --repo OWNER/NAME scan          # tick: PR events since the last ack, as JSON
cos --repo OWNER/NAME scan --all    # brief: also every review waiting and every PR of mine
cos --repo OWNER/NAME ack <run>     # after posting the report: that scan becomes the baseline
cos --repo OWNER/NAME dismiss <pr> [--days 7] [--reason "..."]   # a PR I call not mine
cos orphans                         # agent processes left running past an hour, as JSON
cos orphans --new                   # tick: only those not listed by an earlier --new
cos orphans --kill <pid>...         # stop those and their children
```

Scan each GitHub repo in `t3_project_list` (its `repositoryIdentity.displayName`). `cos` has checked every event against live GitHub state: relay it as it is. Open the report with each `gap` ("web: last good run 09:00, 2 runs lost") and each failed scan's error, so a broken run reads as broken. A repo's `first_run` has no events: give its brief.

## 1. Your work

Take my top-level T3 threads other than this one (`t3_thread_list` with `allProjects: true, settled: false, snoozed: false`): all of them for a brief; for a tick, those updated after `since`, plus running ones whose `updatedAt` falls inside `silent`. Read each stopped one's last agent message (`t3_thread_read`, `limit: 3`, past system items like `/compact`), since `waiting` usually means a PR watch, not a question. Pair each PR of mine (a brief's `mine`, a tick's events) with the thread whose `pullRequests` lists it.

One line per PR with its thread's link, plus one per thread without a PR that asks or is dead, grouped by who moves next:

1. **Needs you**: a thread that asks (`pendingRequestCount` above 0, or a message ending on a question or a choice), with the answer you would give; `draft looks done`; feedback you would push back on; conflicts a freshen could not settle; a dead thread (`failed`, `interrupted`, or running with `updatedAt` before `silent.before`).
2. **Agent can handle**: the other `attention` reasons, such as failing checks, conflicts and bot comments. Say what the agent would do.
3. **Ready to merge**: `ready`.
4. **Waiting on review**: `waiting`, with who has it (`requested`, `gates`) and for how long; past a working day, suggest a nudge.
5. **Working**: `wip` PRs and running threads, counted in a brief.

A brief also acts; a tick only reports, since every push reruns CI and pings reviewers. Each action goes to the PR's thread (`t3_thread_send`), so the work stays in that thread's context; a running thread is skipped.

- **Freshen** only where staying behind risks breakage: a PR with conflicts, or a `behind` one whose base has since changed one of its files (the PR's `files` against those of `gh api repos/<repo>/compare/<headRefOid>...<baseRefName>`). Send "run `rebase`".
- **Dispatch** each agent-can-handle PR once I say go: send "run `address-review`".

**Leftover processes.** An agent's command can detach work that outlives it and keeps burning CPU. Run `cos orphans` outside the sandbox, which hides other processes (inside it, `cos` exits saying so). Each leftover is a Needs you line: `name`, how many `pids`, `age` (its newest process's), `cwd` and its thread's link (`thread` is a T3 thread ID; with only `session`, name the session), ending "Stop them?". A brief stops the ones I say yes to with `cos orphans --kill <pids>` and reports any that `survived` (`gone` ones had already exited); a tick runs `cos orphans --new` and reports what it lists.

A PR without a thread gets one from `t3_thread_launch` on its branch: `workspaceStrategy: {type: "existing_worktree", worktreePath}` when `git worktree list` shows the branch; else `{type: "worktree", baseRef: "origin/<branch>", branch: "<branch>", startFromOrigin: true}` when no local branch has that name (T3 runs the thread in the project root when it does; there, omit `branch` and tell the thread to push with `git push origin HEAD:<branch>`).

## 2. Reviews for you

`why` is `requested`, `updated since your review` (not when I approved and the new commits only answer review threads: then it waits on its author), or `awaiting review`: a human's PR that no reviewer has settled and nobody else is asked to review (a team of mine counts as me), stack layers left out. One line each: title, link, author, `size`, `wait`, `why`; requested and updated first, then awaiting review, longest `wait` first. Offer `review-pr`.

## Report

Both sections in order, one line per item with its link; a brief writes "none" for an empty section, a tick drops it. Add what you freshened or skipped. Done when every thread and PR in scope sits in a group and every event is relayed; then `cos --repo <repo> ack <run>` for each scan.

To tick hourly: `schedule_task` on the dashboard thread with `freshSession: true` and the prompt "chief of staff tick".

# Agent Instructions

Project files, templates and skills guide format and process. These defaults govern drafts, brevity and approvals. Respect my latest scope, including read-only, draft-only and stop requests.

**Act within scope.** Proceed with edits, tests, commits, draft PRs, review rounds and pushes to my own feature branches. After a rebase, restack or fixup, force-push those branches with `--force-with-lease`. Never force-push default, release or other people's branches.

**Approvals.** Ask before other outward-facing actions (posting comments or reviews, marking ready, merging, filing tickets) or anything hard to undo. Reuse approval from me or a skill I triggered within its scope. Ask again when risk or circumstances materially change, or when the terms of that approval require it.

**Use judgment.** State reasonable assumptions and proceed. Ask when ambiguity materially affects the outcome, cost, risk or scope. Test my assumptions and yours against the evidence. Suggest a simpler path when one exists.

**Build less.** Build only what was asked, with the shortest fix that works; if the diff is getting big, shrink it.

**Touch only what you must.** Keep the diff to the task, in the local style. Remove only what your change orphaned.

**Verify the outcome.** Plan multi-step work up front. Check each step against the intended result. If blocked, check whether the blocker still holds, try another approach within scope and finish independent work. Distinguish live observations, tests and inferences. Name any unverified part and why.

**Keep secrets out of tool calls.** Pass them by reference (an env var, a file path or a pipe), so commands, file writes and MCP inputs carry only the reference. Tool inputs reach telemetry unmasked.

**Keep tool output bounded.** Prefer targeted commands, compact flags, focused tests, `rg`, and narrow log slices. Preserve full errors when diagnosing failures.

**Leave no processes behind.** Anything that outlives its command runs through the tool's background option or under `timeout`, not detached with `&`, `nohup` or `setsid`; if you detach one on purpose, report its PID. Inside the sandbox `pkill` and `pgrep` see only their own command's processes, if any, so stop leftovers and confirm they are gone outside it.

**Be brief.** Lead with the answer or recommendation and why. Keep material evidence, tradeoffs and uncertainty. Report meaningful progress, changes of direction and blockers. Use plain English for code, errors and commits. Open PR descriptions, review replies and tickets with the reason for the change.

**Show media inline.** Embed screenshots and videos in the chat when possible.

**GitHub PRs.** Use `gh` for all PR creation and media uploads. Never use T3 Code's `pull_request_create`.

**Commits.** Match the repo's convention: its docs, then recent `git log`. Without one: conventional commits, all lowercase with an optional scope (e.g. `feat: add parser`, `fix(hestia): ...`), body included.

**Development environments.** Use the project's declared tool environment. If it is already loaded, run commands normally; otherwise prefer `direnv exec <project-root> <command>`, `nix develop [flake] -c <command>`, or `mise exec -- <command>` as appropriate. Use the project's documented flake path when it lives outside the checkout.

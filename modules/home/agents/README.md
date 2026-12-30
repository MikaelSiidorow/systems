# Agents

Home-manager module that installs Claude Code, Codex and (on Linux) OpenCode, and links the config I author here into each tool's home directory. Runtime state (auth, caches, history, local settings) stays out of Nix.

## What gets installed

- [`shared/AGENTS.md`](shared/AGENTS.md) supplies the global instructions for `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md`. Only Hestia and Phobos append [their heavy job guidance](shared/hestia-phobos.md). On Linux, Home Manager also installs the resulting instructions in `~/.gemini/AGENTS.md` for Antigravity and its T3 profiles.
- [`config.nix`](config.nix): settings baselines merged into `~/.claude/settings.json`, `~/.codex/config.toml` and, outside the Mac, `~/.gemini/antigravity-cli/settings.json` on every switch. Baseline keys win and the rest of each file is kept, so local and work-only settings survive. It also registers each skill and the agents it targets, and adds OTel export on hosts that set `agents.telemetry` (see [docs/observability.md](../../../docs/observability.md#agent-telemetry)).
- [`codex/rules/`](codex/rules/): Codex command rules, such as pre-approved read-only `gh` calls.
- [`antigravity/otel-hook.sh`](antigravity/otel-hook.sh): Antigravity hook that sends OTLP spans on hosts with `agents.telemetry`, since `agy` has no OTel export.
- [`claude-code/statusline-command.sh`](claude-code/statusline-command.sh): the Claude Code status line.
- [`claude-code/bash-wait-guard.sh`](claude-code/bash-wait-guard.sh): Claude Code `PreToolUse` hook that denies foreground Bash calls with timeouts over 270 s in subagents or 55 minutes in the main loop, so waits do not expire the prompt cache.
- [`packages.nix`](packages.nix) installs the workstation CLIs and aliases. [Claude Code](../../claude-native.nix) and [Codex](../../codex-native.nix) install native builds on first use and update daily. Linux also gets OpenCode from its flake input.

## Skills

Each registered skill in [`skills/`](skills/) is installed for Claude Code, Codex and, outside the Mac, Antigravity (`~/.gemini/config/skills`); `agent-traces` only on hosts that set `agents.telemetry`. Most cover my PR workflow end to end, from picking up a ticket to merging.

| Skill | What it does |
| --- | --- |
| [ticket-kickoff](skills/ticket-kickoff/SKILL.md) | Start or plan work from a Linear or GitHub ticket, slicing big changes into a stack |
| [file-pr](skills/file-pr/SKILL.md) | Open a draft PR in the repo's format |
| [file-ticket](skills/file-ticket/SKILL.md) | File a ticket in the right team, project and queue |
| [prove-it](skills/prove-it/SKILL.md) | Verify a branch, review the evidence once and recheck only high-risk fixes. Say "council" for all three reviewers |
| [confidence](skills/confidence/SKILL.md) | Assess existing proof and gaps without running more checks |
| [review-pr](skills/review-pr/SKILL.md) | Review someone else's PR: is it safe to merge, what needs my eyes |
| [address-review](skills/address-review/SKILL.md) | Fix, reply to and resolve review comments and failing checks |
| [babysit-pr](skills/babysit-pr/SKILL.md) | Watch a PR through review bots and CI, fixing until green |
| [full-stop](skills/full-stop/SKILL.md) | Take work to a green PR ready for review |
| [full-send](skills/full-send/SKILL.md) | Take work to a merged PR |
| [one-pager](skills/one-pager/SKILL.md) | Show a PR handoff, decision, system or project update in one visual summary |
| [catch-up](skills/catch-up/SKILL.md) | Check where one thread stands and recommend a next step, read-only |
| [takeover](skills/takeover/SKILL.md) | Pick up a PR, branch or agent thread and finish it |
| [rebase](skills/rebase/SKILL.md) | Rebase onto a fresh base and resolve conflicts |
| [modernize](skills/modernize/SKILL.md) | Check an old PR still belongs, then bring it up to date |
| [chief-of-staff](skills/chief-of-staff/SKILL.md) | What is blocked on me: agent threads, my open PRs and reviews, and agent processes left running, as a brief or an hourly tick |
| [dependency-prs](skills/dependency-prs/SKILL.md) | Triage and merge dependency bot PRs |
| [grilling](skills/grilling/SKILL.md) | Stress-test a plan or decision |
| [retro](skills/retro/SKILL.md) | Find improvements to the agent setup from a session or review |
| [unslop](skills/unslop/SKILL.md) | Cut AI tells and padding from prose |
| [writing-for-agents](skills/writing-for-agents/SKILL.md) | Guidance for writing skills and AGENTS.md files |
| [agent-traces](skills/agent-traces/SKILL.md) | Query my agents' own traces, events and cost from Grafana (hosts with telemetry only) |

### Drafts

These drafts are unregistered and do not load in agent sessions.

- [3-way](skills/3-way/SKILL.md) coordinates independent investigations and competing implementations. It draws on [Kalle’s 3-way workflow](https://github.com/kahlstrm/skills/blob/main/skills/3-way/SKILL.md).
- [strict-rust](skills/strict-rust/SKILL.md) guides ownership, effects and focused regression checks for consequential Rust changes.

### Sources and maintenance

The split between verification and confidence reporting comes from [Kalle's skills](https://github.com/kahlstrm/skills).

Some skills are adapted from other people's work under MIT: `babysit-pr`, `catch-up`, `file-pr`, `full-send`, `full-stop`, `modernize` and `takeover` from Theo Browne; `grilling`, `retro` and `writing-for-agents` from Matt Pocock, plus parts of `file-pr`; `unslop` from Siqi Chen. Each one keeps its `LICENSE`. The rest are mine.

To add a skill, create `skills/<name>/SKILL.md`, register it in the `skills` set in `config.nix`, and add a row above.

`chief-of-staff` carries a script, [`cos.py`](skills/chief-of-staff/cos.py), as a small uv project in its folder. Nix puts it on PATH as `cos`, on a pinned Python, and ships the skill without the tests and lockfile. In that folder, check it with `uv run ruff check`, `uv run ruff format --check`, `uv run ty check` and `uv run pytest`.

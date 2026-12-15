---
name: file-pr
description: Use when the user asks to create a PR, update its description, or attach images or videos to it.
---

# File PR

For attachments alone, check the media for secrets and private details, then go straight to **Publish**. Target the requested PR and omit body flags to preserve its description.

Check whether the branch already has a PR; if so, update it instead. The base is the one the caller names (a stacked slice targets the slice before it), else the default branch; use it for the diff and `--base`. Review the diff against it to make sure it matches the goal.

Follow the repo's title convention and required PR format (skill, template, docs, then recent merged PRs). Tick only what you verified. Link the ticket if named.

Read `PR.md` in the `one-pager` skill for the title, opening sentence and visual. Reuse proof from the caller or capture it now. Keep the rest to proof, risk and required fields. Put useful detail behind one `<details>` block.

**Proof.** Reuse the current `prove-it` result or assess the available evidence with `confidence`. Start the template's verification section or `## Proof` with **Confidence** followed by the verdict in inline code. Give the shortest observed result the visual leaves out. List gaps as `- [ ]` items with an owner. For **Not yet**, open a draft only if explicitly requested and name the blocker.

**Risk.** Name the blast radius and whether a revert fully undoes the change. For a one-way door, say what persists and how to recover. Use the template's risk section or a closing `Risk:` line.

Run the title and body through `unslop`. Check the text and media for secrets and private details.

## Publish

Create a draft with `gh pr create --draft` or update an existing PR with `gh pr edit`.

Pass one `--attach` per file. When writing the body, use the same path in Markdown and on the command line, e.g. `![demo](./demo.mp4)` with `--attach ./demo.mp4`.

If GraphQL rate-limits draft creation, confirm the branch still has no PR before using `gh api repos/{owner}/{repo}/pulls -f title=… -f head=… -f base=… -F draft=true -F body=@<file>` with media placeholders.

In T3 Code, immediately call `link_pull_request` with the full URL after creation, even if an upload failed. If creation failed without a URL, check for an existing PR before retrying.

Verify every intended file has an uploaded URL in the published body. Retry only missing files with `gh pr edit`. Report the PR URL and any remaining gaps.

---

Adapted from Theo Browne's PR skill, with the door and blast-radius call and the before → after proof from [Matt Pocock's pr skill](https://github.com/mattpocock/skills/blob/main/skills/engineering/pr/SKILL.md), both under the [MIT license](LICENSE).

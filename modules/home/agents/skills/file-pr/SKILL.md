---
name: file-pr
description: Open a draft PR in the repo's format. Use when the user asks to file, open or create a PR.
---

# File PR

Check whether the branch already has a PR; if so, update it instead. The base is the one the caller names (a stacked slice targets the slice before it), else the default branch; use it for the diff and `--base`. Review the diff against it to make sure it matches the goal.

Follow the repo's title convention and required PR format (skill, template, docs, then recent merged PRs). Tick only what you verified. Link the ticket if named.

Read `PR.md` in the `one-pager` skill for the title, opening sentence and visual. Reuse proof from the caller or capture it now. Keep the rest to proof, risk and required fields. Put useful detail behind one `<details>` block.

**Proof.** Reuse the current `prove-it` result or assess the available evidence with `confidence`. Start the template's verification section or `## Proof` with **Confidence** followed by the verdict in inline code. Give the shortest observed result the visual leaves out. List gaps as `- [ ]` items with an owner. For **Not yet**, open a draft only if explicitly requested and name the blocker.

**Risk.** Name the blast radius and whether a revert fully undoes the change. For a one-way door, say what persists and how to recover. Use the template's risk section or a closing `Risk:` line.

Run the title and body through `unslop`. Check the text and media for secrets and private details.

## Publish

Open a draft with `gh pr create --draft` or update the existing PR with `gh pr edit`. Put `![demo](./demo.mp4)` or `![what changed](./flow.png)` directly below the opening sentence and pass the matching `--attach ./demo.mp4` or `--attach ./flow.png`. Use a bare path for video. Verify the published body points to the uploaded media. If an upload failed, check for an existing PR before retrying.

If GraphQL is rate-limited, use `gh api repos/{owner}/{repo}/pulls -f title=… -f head=… -f base=… -F draft=true -F body=@<file>` with media placeholders until uploads work again. Report the URL and anything only the user can fill.

---

Adapted from Theo Browne's PR skill, with the door and blast-radius call and the before → after proof from [Matt Pocock's pr skill](https://github.com/mattpocock/skills/blob/main/skills/engineering/pr/SKILL.md), both under the [MIT license](LICENSE).

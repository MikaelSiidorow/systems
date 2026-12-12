# PR descriptions and handoffs

Give the change and its payoff in a short title. Open with one plain sentence about what changes for the reader, then show the visual immediately below it. Reuse that sentence and visual in the handoff. Make one more shortening pass before sending. Keep required facts, drop repetition.

## Choose the visual

- **New feature** — Default to one end-to-end MP4 of the new feature alone, even inside an existing screen. Start where the user starts, in the app or terminal, and finish on the visible result.
- **Changed UI flow or visible bug fix** — Record the same task end to end on the PR base and the candidate. Match the viewport, starting state and test data. Show the old outcome or failure alongside the new result. Align the key action, label **Before** and **After**, and combine both recordings side by side in one MP4. Hold the final frames long enough to compare.
- **Architecture or non-UI change without a user flow** — Draw a small one-pager diagram in HTML or SVG. Show just the changed relationship or path. Label what moves or which decision changed. Export a tightly cropped PNG and check it at PR width. Skip Mermaid. Give the observed result separately.
- **Trivial edits with nothing to illustrate** — Keep the sentence and the check.

Use synthetic data. Watch the exported video for legibility and private details. If recording is blocked, say what prevented it and what you could verify. Keep the missing recording visible as a gap.

Reuse current media. When later fixes change what it shows, refresh the PR and handoff together. For a handoff, embed the published media or link the video directly if the player is unavailable.

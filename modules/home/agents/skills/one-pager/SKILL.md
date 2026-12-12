---
name: one-pager
description: Use for "one-pager", "visualize this" or a visual handoff requested by another skill.
---

# One-pager

Use the current thread by default. If another skill calls you, include every item it requires in one report.

## Choose the view

Pick the smallest view that answers the reader's question.

- **PR** — Put the verdict and PR link first. Show before → after evidence with relevant screenshots or recordings. Keep risk, checks and review status visible, including anything skipped or stale.
- **Decision** — Compare the current approach and options against the same criteria. Lead with your pick and the trade-off that matters.
- **System** — Trace one concrete request or piece of data through the components. Label arrows with what crosses each boundary.
- **Progress** — Show what shipped, what's running and what's blocked. End with any decision the reader needs to make.

Keep observations, estimates and gaps distinct. Give each fact one home. Preserve the scope of the evidence, such as a local test versus a live deployment.

## Deliver

- **Image to share elsewhere** — Deliver a PNG and its path. Stop here.
- **Inline in T3** — Use the host theme and stack content on narrow screens. Pair colour with text. For PRs, use green for two-way risk and clean reviews, amber for one-way risk and other review verdicts. Check `html_preview` at desktop and phone widths. Once both fit without clipping, call `html_render` once with the desktop content height.
- **Inline rendering unavailable or failed** — Give the same report in Markdown with media embedded.

---
name: one-pager
description: Make a visual summary of a PR, decision, system or project. Use when the user asks for a one-pager or says "visualize this", or when another skill requests a visual handoff.
---

# One-pager

Lead with the result or decision. Use the current thread by default. When another skill calls you, keep its required facts, links, verdict and open items together in one report.

## Choose the view

Pick the smallest view that answers the reader's question.

- **PR** — Put the verdict and PR link first. Show what changed with before → after evidence. Embed relevant screenshots or recordings. Keep risk, checks and review status visible, including anything skipped or stale.
- **Decision** — Compare the current approach and options against the same criteria. Lead with your pick and the trade-off that matters.
- **System** — Trace one concrete request or piece of data through the components. Label arrows with what crosses each boundary.
- **Progress** — Show what shipped, what's running and what's blocked. End with any decision the reader needs to make.

Keep observations, estimates and gaps distinct. Give each fact one home. Preserve the scope of the evidence, such as a local test versus a live deployment.

## Deliver

In T3, use the host theme and a layout that stacks on narrow screens. Pair colour with text. For PRs, use green for two-way risk and clean reviews, amber for one-way risk and other review verdicts.

Check the HTML with `html_preview` at desktop and phone widths. Fix clipping and awkward wraps, then call `html_render` once with the desktop content height. Keep the accompanying text to anything the reader still needs to act on.

If inline rendering is unavailable or fails, give the same report in Markdown with media embedded. For an image to share elsewhere, deliver a PNG and its path instead.

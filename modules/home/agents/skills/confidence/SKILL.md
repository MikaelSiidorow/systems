---
name: confidence
description: Assess existing evidence for "how confident are we?", "what's verified?" or a change verdict.
---

# Confidence

Report what the evidence supports for the named claim or current diff. Leave running checks and fixing gaps to `prove-it`.

For each behaviour the user relies on and each material risk, cite the strongest evidence you have for this version and environment.

| Evidence | What qualifies |
| --- | --- |
| **Verified live** | You exercised the real user path and saw the expected result. |
| **Tested** | A passing check directly asserts the claim. |
| **Reasoned** | You can trace the behaviour in code or docs. |
| **Unverified** | The claim still lacks support. |

Name the observation, command or source. A mocked test can verify the caller while the integration remains unverified. Reuse earlier results only where the relevant code, inputs and environment still match. A reviewer's agreement adds no evidence by itself.

Choose the first matching verdict for the claim or revision.

- **Not yet** if a real bug, failing required check or material gap remains. Say what would clear it.
- **Ship with caveats** if the remaining uncertainty is bounded and safe to accept. Name who or what can check it.
- **Ship** when the evidence covers the intended behaviour and material risks.

On its own, lead with the verdict and what it covers. When called by another skill, return the verdict, evidence and gaps for its report. The verdict grants no permission to publish or merge.

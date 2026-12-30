# Choosing evidence

Ask which wrong result could still pass the current checks. Extend the closest existing case if it can distinguish that result. Stop when the scoped behavior and required gates are covered. Test count and coverage percentage alone are poor reasons to add or remove a case.

| What could fail?                                   | Cheapest useful starting point                                                                                      |
| -------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| A decision, arithmetic limit or retry transition   | Drive the real function with explicit inputs. Use an independently stated outcome.                                  |
| A race or recovery sequence                        | Force the relevant order with a controlled clock, barrier or injected completion. Show the fault actually occurred. |
| A transaction, constraint or persistence guarantee | Exercise the real dependency. A fake can agree with the same mistaken assumption.                                   |
| A client fails to display a refusal                | Exercise the UI once it is ready. Confirm the intended screen loaded before asserting absence.                      |

A test for a refused write and a test for how the UI renders that refusal catch different failures. Keep both when both matter. Put detailed permutations in the layer that decides them.

- For a regression, show the check fails for the intended reason before the fix and passes after. A temporary fault can establish sensitivity without a permanent mutant suite.
- Before deleting overlapping coverage, demonstrate that the retained case fails on the same fault and preserves the original observable guarantee. Preserve distinct integration and recovery boundaries.
- For generated failures, keep the smallest reproducible input, original run parameters and first differing observable. Distinguish sampled runs, bounded exploration and proofs.
- When cost matters, use existing timing output to identify repeated builds, waits or fixtures. Preserve required checks. Avoid expanding a local fix into a test-suite rewrite.

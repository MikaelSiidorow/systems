# Combine candidates

Use isolated worktrees from the same commit. In T3 request worktree isolation through the delegation tool. Each family owns a complete solution and focused evidence. Keep candidate commits local. Reserve expensive shared checks for integration unless they are essential to distinguish the candidates.

## Choose one change

Freeze the candidates. Have the authors inspect all available candidates read-only, including their own. Ask which behavior, test or simplification to keep and which cost or regression argues against each approach.

Reject a test that would pass even with the claimed behavior broken. For example, check that the correct page loaded before trusting an absent error message.

Start from the smallest candidate that satisfies the acceptance criteria. Bring in another piece only for a named gap. Leave unrelated refactors, hypothetical edge cases and general abstractions out. If a candidate exposes a separate problem, report it separately.

For every proposed test, name the specific regression it catches. When three agents test the same failure, keep the clearest sensitive case at the cheapest layer that reproduces it. Prefer extending an existing fixture. Keep another layer when it can fail independently, such as a database constraint versus a client rendering the error. Before removing existing coverage, demonstrate the retained test fails for the same bug.

## Verify the result

Run the repository's required checks on the combined change once, respecting host and queue limits. Include checks deferred by the authors. Have fresh reviewers from the participating families independently inspect that exact candidate and its evidence in one parallel round. Reuse an equivalent requested review round and follow repository-specific limits.

Resolve findings against the original scope. For accepted fixes, rerun affected checks and any certification invalidated by the edit. Follow required re-review rules. Stop when the scoped behavior is verified or a concrete blocker remains. Report missed checks or reviewers, residual disagreements and the evidence that determined the choice.

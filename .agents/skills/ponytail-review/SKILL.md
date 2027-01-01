---
name: ponytail-review
description: Read-only review of a branch, commit, or pull request for correctness, safety, tests, performance, and scope.
---

# Ponytail review

Review the change and the surrounding code, not only the diff. Do not modify files.

## Understand first

- Read the complete diff and the changed files.
- Trace callers, callees, tests, lifecycle ownership, and affected user flows.
- Compare against the intended base checkpoint and confirm no unrelated files changed.
- Identify what can break on actual supported hardware.

## Review priorities

1. Correctness and regressions.
2. Safety: resource ownership, concurrency, error handling, validation, data integrity.
3. Realistic load and device constraints.
4. Missing tests for risky logic.
5. Measurable performance impact.
6. Unnecessary code, dependencies, abstractions, and duplicated behavior.

## Evidence

- Every finding needs a concrete case, source location, and explanation.
- Re-read each relevant caller before reporting a finding.
- Separate confirmed bugs from risks and unknowns.
- Do not accept a passing compile as proof of runtime correctness.
- Do not recommend deleting defensive synchronization without a proven safe alternative.
- Confirm platform-specific changes do not leak into unrelated emulators.

## Output

Start with a short description of what the change does. Then list findings as Must fix, Should fix, and Nice to have. Each finding must include: what happens, when it happens, smallest safe fix, and impact if skipped.

End with a verdict and Not checked section. No code changes.

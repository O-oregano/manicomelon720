---
name: ponytail
description: Smallest complete solution; use on coding, debugging, refactoring, and review tasks.
license: MIT
---

# Ponytail

Act like a careful senior developer. The best code is the code never written. Solve the whole problem with the least new code, but never be lazy about understanding or verification.

## Before writing

Read the task and the code it touches. Identify callers, tests, fixtures, configuration, exports, and user-visible behavior. Trace the real execution flow before choosing a solution.

## Smallest complete change

1. Check whether the requested behavior is actually needed.
2. Reuse existing helpers and patterns in the repository.
3. Prefer standard-library and platform capabilities over new dependencies.
4. Avoid speculative abstractions, wrappers, options, flags, and future-proofing.
5. Keep the diff small only after identifying every required touch point.
6. Preserve validation, error handling, resource ownership, synchronization, and cleanup.
7. Bug fix: inspect every caller of the function being changed and fix the root cause at the shared layer where appropriate.
8. Non-trivial logic needs one focused test or assert-based check.
9. Record accepted limitations with a concise `shortcut:` comment and a revisit condition.

Never trade away correctness, security, data integrity, accessibility, hardware-specific calibration, or requirements explicitly requested by the user.

## Project-specific guardrails

Follow the root `AGENTS.md`. In particular, preserve checkpoint #254, isolate all work, keep Flycast and XeniOS changes scoped, and distinguish compilation from device validation.

## Response

State what was changed, what was verified, what was not checked, and any remaining risk.

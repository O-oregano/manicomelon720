# Agent working rules — manicomelon720

Apply the Ponytail approach: understand the real flow first, then make the smallest complete and testable change. Prefer existing code and platform features. Do not add abstractions, dependencies, flags, or speculative features without a demonstrated need.

## Project safety rules

- Preserve known-good checkpoints. The integration branch must remain based on the verified #254 source commit unless the user explicitly authorizes a different base.
- Never push experimental work directly to the default branch or merge a pull request without the user's explicit approval.
- Keep investigations, diagnostics, and fixes in isolated branches. Do not rewrite history or force-push.
- Do not modify Flycast to solve a problem demonstrated only in XeniOS. Keep platform-specific behavior scoped to its platform.
- XeniOS Xbox Original and Xbox 360 menus and launch paths must remain exclusive to those platforms.
- Treat Xbox Original and Xbox 360 as distinct launch routes. Do not infer engine selection from file extension alone where library metadata is available.
- Do not claim a build, IPA, test, or runtime behavior succeeded unless the corresponding GitHub Actions run, artifact, or device test proves it.
- A green compile is not proof of runtime correctness. Require relevant device tests and logs for lifecycle, input, video, and audio changes.
- Before changing lifecycle code, trace all callers and the full ownership sequence across Swift, Objective-C++, C++, Metal, audio, and worker threads.
- Never remove joins, synchronization, validation, cleanup, or error handling merely to avoid a hang. Prove the replacement preserves resource lifetime and ordering.
- Reduce diagnostic overhead only after identifying which counters are needed. Preserve state transitions and errors; do not silently remove useful diagnostics.
- Do not make broad performance changes without a baseline and a measurable target.

## Before implementation

1. Read the exact files and callers touched by the task.
2. Trace the real flow end to end and identify ownership, thread, queue, callback, and teardown boundaries.
3. Compare against the last verified checkpoint and list the exact expected diff.
4. Identify tests and device checks that can falsify the proposed fix.
5. Prefer a small static check or focused test for non-trivial logic.
6. If evidence is insufficient, report the uncertainty and continue investigating instead of guessing.

## Reporting

For every task, state what was changed, what was actually verified, what was not checked, and any remaining risk. Distinguish source inspection, successful compilation, artifact creation, and device validation.

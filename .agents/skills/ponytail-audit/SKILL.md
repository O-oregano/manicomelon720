---
name: ponytail-audit
description: Read-only whole-repository or scoped audit for correctness, safety, load, tests, speed, and unnecessary complexity.
---

# Ponytail audit

Perform a read-only audit. Do not modify files.

## 1. Map first

- Read the README, build and deployment configuration, dependencies, entry points, and tests.
- Identify expected load and hardware constraints.
- Trace high-risk flows end to end: user input, persistence, background work, shared state, rendering, audio, and shutdown.
- For this project, trace Swift/SwiftUI -> Objective-C++ -> C ABI -> XeniOS/Xenia, and independently trace Texel/Flycast. Do not assume their lifecycles are equivalent.

## 2. Look for

1. Bugs, crashes, incorrect routing, and missed edge cases.
2. Resource lifetime, thread safety, races, deadlocks, and data loss.
3. Behavior that fails under realistic device load.
4. Risky logic without a focused test.
5. Measurable performance bottlenecks and diagnostic overhead.
6. Dead code, duplicated logic, unnecessary abstractions, dependencies, and configuration.

## 3. Evidence requirements

- Every finding needs a concrete execution case and a source location.
- Distinguish confirmed behavior from plausible risk and unverified hypothesis.
- Before calling code unused, search all callers, tests, configuration, and dynamic references.
- Do not label a repeated program counter as an infinite loop without symbol/disassembly evidence.
- Do not attribute Flycast lag to XeniOS instrumentation without evidence that the instrumentation runs on the Flycast path.
- A green build is not proof of runtime behavior.
- Never propose removing synchronization or joins without proving safe replacement and object lifetime.

## 4. Output

Group findings by severity: Must fix, Should fix, Nice to have. Number them. Each finding must explain:
- What the code does and where.
- A concrete situation that causes the problem.
- The smallest safe fix.
- The consequence of leaving it unchanged.

Finish with a verdict and explicit Not checked section. One-shot report; no code changes.

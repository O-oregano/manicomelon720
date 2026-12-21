# XeniOS engine extraction probe

Status: first isolated compilation experiment; no Texel runtime integration is claimed.

## Why this stage exists

The pinned XeniOS revision currently defines its iOS product as the `xenia-app` bundle. The iOS bundle target links the ARM64 CPU backend, Metal GPU, kernel, audio, HID, VFS, and other engine subsystems directly. It also owns UIKit lifecycle, launcher, GPU Lab, app resources, and IPA packaging.

Before refactoring that graph into a reusable engine library, this branch runs an independent iOS arm64 configure and attempts to compile the core engine subsystem targets without building or packaging `xenia-app`.

## Probe workflow

- Workflow: `.github/workflows/probe-xenios-engine.yml`
- Upstream: `xenios-jp/XeniOS`
- Pinned source commit: `ab7a8608fc9953f947c94114650cd7b50df20c10`
- Target: iOS device, arm64, minimum iOS 26.0
- Build configuration: Release, LTO disabled for faster iteration
- Excluded: `xenia-app`, standalone IPA packaging, app signing, app entry point

The workflow records the generated CMake/Ninja target graph and compiles the native engine subsystem targets independently. It uploads the target list, per-target logs, and CMake cache even if the build fails.

## What a successful probe proves

A successful run proves that the selected engine subsystem targets can compile for iOS arm64 without building the standalone XeniOS app target. It does **not** prove that the subsystems can yet be linked into a single reusable framework, that a stable C ABI exists, or that Texel can run a game.

## Next extraction work after the probe

1. Use the generated target graph and compile results to define the minimum dependency closure.
2. Identify app-owned singleton/lifecycle dependencies currently pulled in by the selected libraries.
3. Add a dedicated engine host target that excludes the standalone launcher and UIKit app lifecycle.
4. Introduce an opaque-handle C ABI and a create/destroy smoke test.
5. Only then build an XCFramework/static package and implement the Texel-side native adapter.

Do not merge into the stable build branch until the independent engine package and in-process runtime tests pass.

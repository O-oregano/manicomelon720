# XeniOS host bridge design for Texel

Status: iOS arm64 engine-link and C ABI smoke probe passed. Production runtime integration is not implemented.

## Verified build boundary

The pinned XeniOS source is `xenios-jp/XeniOS` at `ab7a8608fc9953f947c94114650cd7b50df20c10`. The host-link workflow builds the selected engine dependency closure and links a small C ABI smoke executable without linking XeniOS's UIKit application entry point.

The current probe exposes:
- `xe_texel_abi_version()`
- `xe_texel_session_create(...)`
- `xe_texel_session_destroy(...)`

The create function only constructs `xe::Emulator`. It does not initialize the emulator, create graphics/audio/input subsystems, attach a display surface, or launch a title. The successful link therefore proves symbol/dependency compatibility for this host probe, not a usable emulator runtime.

## Important API finding

In the pinned `src/xenia/emulator.h`, `xe::Emulator` requires a host-owned setup sequence:
1. Construct the `Emulator` with sandbox storage/content/cache paths.
2. Call `Emulator::Setup(...)` with a host display window, optional ImGui drawer, CPU backend requirement, and audio/GPU/input factories.
3. Call `Emulator::SetupSubsystems()` after per-game configuration is applied.
4. Use the appropriate title-launch path from the host integration.
5. Tear down subsystems and emulator state on a controlled lifecycle.

The existing XeniOS `EmulatorWindow` is part of its app UI layer and owns window/presenter/input interactions. It must not simply be embedded in Texel. Texel must provide an adapter implementing the required Xenia UI window/presenter abstractions or an equivalent supported surface bridge.

## Production integration requirements

### 1. Host-owned display and graphics
- Keep Texel as the sole UIKit application and window owner.
- Bridge Texel's Metal view/drawable into XeniOS's Metal graphics backend.
- Do not instantiate XeniOS's app delegate, launcher, `EmulatorWindow`, or `main()`.
- Verify drawable lifecycle, resize, orientation, frame pacing, and teardown before exposing game launch.

### 2. Audio and input
- Supply an audio factory that uses the iOS audio backend and obeys Texel's audio-session ownership.
- Supply an input factory that maps GameController/touch input to XeniOS HID.
- Ensure all host UI callbacks are marshalled to the main thread.

### 3. Session lifecycle and C ABI
- Keep C++ types, STL containers, exceptions, and Objective-C objects behind the C ABI.
- Add explicit prepare/setup, load-title, stop, status, and error functions only after the host surface and factory contracts are implemented.
- Every C ABI entry point must catch C++ exceptions and return a stable result code.
- Destruction must stop active titles, tear down subsystems, join worker threads, and be safe to call once.
- Do not report "ready" merely because the `Emulator` constructor succeeded.

### 4. Swift integration
- Add a Swift owner for the opaque session handle only after the C header is part of the Texel Xcode target/module map.
- Swift must own paths under the app sandbox and serialize lifecycle operations.
- UI state must distinguish created, preparing, ready, running, stopping, stopped, and failed.
- The Swift layer must not call into the engine from arbitrary UI callbacks while teardown is in progress.

### 5. Validation gates
1. **Link gate — passed:** iOS arm64 C ABI smoke executable links against the selected engine libraries.
2. **Constructor gate — passed in smoke test:** opaque session allocation and destruction link and execute in the CI smoke executable.
3. **Setup gate — pending:** create a host-owned display/window adapter and successfully call `Emulator::Setup`.
4. **Subsystem gate — pending:** start and stop Metal, audio, and HID through Texel-owned factories.
5. **Lifecycle gate — pending:** repeat prepare/load/stop/destroy cycles and verify error propagation and thread teardown.
6. **Device gate — pending:** install a test IPA and verify rendering/input/audio on the target iPhone.
7. **Game gate — pending:** launch a user-provided game image only after the prior gates pass.
8. **JIT gate — separate:** verify the actual execution backend and any required JIT permission path on the target iOS version. A successful arm64 build does not establish JIT availability.

## Immediate next implementation

Do not extend the C ABI with a fake `prepare` function that merely returns success. First inspect and implement the narrowest Texel-owned host surface adapter for XeniOS's `ui::Window` / Metal presentation requirements. Then wire real audio and HID factories and expose the lifecycle through the C ABI. This is the blocking engineering task before a meaningful Swift wrapper or integrated IPA can be produced.

## Distribution and legal boundaries

Keep proprietary Xbox firmware, keys, game images, and user content out of the repository and build artifacts. Users must provide content they have rights to use. Preserve XeniOS, Texel, and dependency license notices and review redistribution obligations before shipping.

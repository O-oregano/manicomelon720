# XeniOS -> Texel integration: engineering plan

Status: architecture investigation complete; no XeniOS runtime is embedded in Texel yet.

## Confirmed source facts

- Texel 1.0.5 is not a generic plug-in host for arbitrary native emulator engines. Its primary session path is built around `LibretroCore` and `EmulatorSession`, which assume the libretro C ABI (`retro_* ` entry points, callbacks, frame/audio/input flow).
- Texel also contains non-libretro integrations (for example Switch and Wii U), but those are bespoke engine/session implementations. This is the relevant precedent for XeniOS.
- XeniOS is an iOS application target, not a ready-made XCFramework or libretro core. Its iOS CMake target builds `xenia-app` from `xenia_main_ios.mm` and links the emulator's C++ subsystems directly into that app.
- XeniOS iOS build currently requires iOS 26.0 or newer and ARM64. That is compatible with the project's accepted iOS 26+ deployment target, but it is not compatible with retaining an iOS 18 minimum.
- XeniOS's native path includes the AArch64 CPU backend, Metal GPU, Apple audio, iOS HID/touch, and an iOS-specific app/lifecycle layer. It has a built-in JIT helper extension in its own app packaging.
- The user's existing XeniOS IPA working proves that the standalone app launches; it does not prove that the emulator engine can be embedded or that games run inside Texel.

## Integration decision

Do not copy the XeniOS app bundle, rename its executable, or try to load its IPA as a framework. That would create two apps/UI lifecycles, duplicate entitlements/extensions, and no supported engine boundary.

Treat XeniOS like Texel's bespoke Cemu integration: extract a reusable engine target from the XeniOS CMake graph, then host it from a Texel-side adapter.

## Required upstream extraction

1. Add an engine-only CMake target that links the required Xenia subsystems but excludes:
   - `xenia_main_ios.mm`
   - XeniOS launcher/dashboard and app lifecycle ownership
   - standalone app bundle metadata and app-only resources
   - the standalone JIT helper extension (JIT capability must be supplied/validated by the host app)
2. Define a narrow C ABI (opaque engine/session handle) for:
   - create/destroy engine
   - configure writable storage/cache/content paths
   - load/unload an Xbox 360 title from a host-provided path
   - start/pause/resume/stop
   - submit controller/touch input
   - expose video presentation through a documented Metal-compatible surface or callback
   - deliver audio through a host-owned output callback
   - report structured state/errors/logs
3. Keep all C++ implementation and Xenia headers behind the C ABI. Do not expose C++ standard-library types across the boundary.
4. Package the engine and its dependent resources/libraries for iOS arm64. Confirm static vs dynamic linking, symbol visibility, rpaths, resource bundle paths, and code-signing behavior in an unsigned IPA build.
5. Add license/acknowledgement notices for every redistributed dependency and verify all source/binary redistribution terms before shipping.

## Texel-side adapter

After the engine-only target and ABI exist, implement a dedicated XeniOS session/adapter alongside Texel's existing bespoke integrations. Do not force Xbox 360 through `LibretroCore`.

The adapter must own the engine handle and translate Texel's lifecycle, game URL/security-scoped access, save paths, controller events, display lifecycle, and audio route into the C ABI. It must stop and release the engine cleanly when the user exits a game or the app backgrounds.

## Validation gates

- Gate A: XeniOS engine-only target builds for iOS arm64 with no XeniOS app entry point.
- Gate B: C ABI smoke test creates and destroys an engine without launching a second app.
- Gate C: Texel builds with the adapter present but disabled by default.
- Gate D: Texel launches a legal user-provided Xbox 360 image through the adapter; logs confirm in-process execution.
- Gate E: video, audio, controller input, suspend/resume, storage, JIT, and repeated launch/exit tests pass on the target iPhone.
- Gate F: final IPA contains one Texel app, one launcher/UI, correctly signed extensions/entitlements, and all required acknowledgements.

No gate is considered passed from a successful compile alone. Do not merge this branch into the stable build branch until the runtime gates pass.

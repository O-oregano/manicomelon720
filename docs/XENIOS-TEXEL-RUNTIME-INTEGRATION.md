# XeniOS runtime integration in Texel

## Current checkpoint

The XeniOS iOS framework and its C ABI host bridge have compiled and passed the framework packaging/link smoke workflow. The Swift adapter and Texel-owned CAMetalLayer surface have separately passed iOS SDK type-checking.

This branch adds a reproducible integration build that stages those Swift sources into the pinned Texel source tree, embeds the XeniOS framework in Texel.app, and attempts an unsigned iOS 26+ archive.

## Build workflow

- Workflow: `.github/workflows/xenios-texel-integration-build.yml`
- Texel source pin: `adb03092da2fec7919fa73d64512d538eb02097a`
- XeniOS framework artifact: workflow run `50732721478`, artifact `xenios-texel-framework-ios-arm64`
- Adapter sources: `integrations/xenios/texel-adapter/`
- Deployment target for this integration build: iOS 26.0

The workflow adds the Swift sources to the Texel target and embeds `XeniOS.framework` under `Texel.app/Frameworks`, where `XeniOSCore` loads it through `dlopen`.

## What a green run proves

A green run proves that:
1. The pinned Texel source accepts and compiles the adapter sources.
2. Xcode can create an unsigned Texel archive with the XeniOS framework embedded.
3. The framework binary is present in the app bundle and its dynamic dependencies can be inspected.
4. The archive can be packaged as an IPA-shaped ZIP.

It does **not** prove that the XeniOS emulator initializes, that a game launches, or that Metal video, PHASE audio, controller input, JIT, suspend/resume, or storage work on-device.

## On-device controller route diagnostics

The XeniOS player shares `XeniOS-video-diagnostics.log` through its
**Compartir diagnóstico** button. The log records iOS GameController profile
states (`gamecontroller_profile_state`), touch events and resolved XInput
(`touch_began`, `touch_resolved_state`, `touch_hid_poll`), SDL discovery and
button/axis/XInput events (`bluetooth_*`), and host lifecycle stages (`xenios_*`).
The Swift monitor samples profile values without replacing GameController's
`valueChangedHandler`.

Compare the first and last markers to locate the boundary that did not complete.
For example, `bluetooth_sdl_setup_wait_begin` without
`bluetooth_sdl_setup_wait_return` means the caller is still waiting for SDL's
worker; `bluetooth_sdl_dispatch_sync_begin` without the callback/return markers
narrows the wait to its main-thread Gamepad dispatch. A log shows the last
completed stage, not a thread stack, so it narrows the cause rather than proving
the exact blocked instruction.

This run-94 baseline does not include the later native Apple-to-XInput driver,
so `native_xinput_state` is not expected. An Azahar/3DS title can check iOS and
that core's controller path, but only an XeniOS title can validate XeniOS' own
controller bridge.

## Next runtime gates

1. Add a Texel-owned player/session entry point that creates `XeniOSSurfaceView`, waits for it to enter a window, attaches the host view/controller, initializes the engine, and launches a user-selected game URL.
2. Verify clean detach and destruction on exit/background.
3. Test on the target iPhone with a legally supplied game image.
4. Validate video, audio, input, JIT, storage, and repeated launch/exit before calling the integration complete.

No ROMs, firmware, keys, or other copyrighted game data are included.

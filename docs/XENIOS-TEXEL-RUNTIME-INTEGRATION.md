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

## On-device startup diagnostics

The integration build records XeniOS startup milestones in
`XeniOS-video-diagnostics.log` and emits the same startup events through
`NSLog` for device-console capture. The SDL path includes markers around the
worker's initialization wait and its synchronous main-queue Gamepad callback;
the C ABI bridge records emulator setup, subsystem setup, presenter attachment,
and title launch.

For the SDL startup path, a normal worker-thread sequence includes
`bluetooth_sdl_setup_wait_begin`, `bluetooth_sdl_events_init_ok`,
`bluetooth_sdl_gamepad_dispatch_sync_begin`,
`bluetooth_sdl_gamepad_main_callback_enter`,
`bluetooth_sdl_gamepad_dispatch_sync_return`,
`bluetooth_sdl_gamepad_init_ok`, and `bluetooth_sdl_setup_wait_return`.
If startup stops at the dispatch-begin marker, capture the device log and
thread state before attributing the stall to a cause; a missing file marker
alone is not conclusive.

Controller diagnostics in the same file compare iOS GameController profile
samples (`gamecontroller_profile_state`) with XeniOS' converted native XInput
samples (`native_xinput_state`) and SDL button/axis events. The Swift monitor
polls profile values without replacing GameController's `valueChangedHandler`.
The player overlay's **Compartir diagnóstico** action exports this log.

An Azahar/3DS game can be a useful separate check that iOS and that core receive
the controller, but it does not verify XeniOS' Apple-GameController-to-XInput
bridge; that path must be tested with an XeniOS title.

## Next runtime gates

1. Add a Texel-owned player/session entry point that creates `XeniOSSurfaceView`, waits for it to enter a window, attaches the host view/controller, initializes the engine, and launches a user-selected game URL.
2. Verify clean detach and destruction on exit/background.
3. Test on the target iPhone with a legally supplied game image.
4. Validate video, audio, input, JIT, storage, and repeated launch/exit before calling the integration complete.

No ROMs, firmware, keys, or other copyrighted game data are included.

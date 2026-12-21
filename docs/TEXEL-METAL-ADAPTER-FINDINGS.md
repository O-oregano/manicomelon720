# Texel Metal adapter findings and first Swift host layer

Status: source audit passed. This is an adapter implementation scaffold, not a working integrated emulator or IPA.

## Pinned source examined

- Texel upstream commit: `adb03092da2fec7919fa73d64512d538eb02097a`.
- XeniOS source commit: `ab7a8608fc9953f947c94114650cd7b50df20c10`.

## Verified Texel patterns

1. Wii U uses a `UIView` subclass whose `layerClass` is `CAMetalLayer.self` (`WiiUSurfaceView`). The native Cemu bridge receives an unretained pointer to that UIView through `cemu_bridge_register_render_surface`.
2. Wii U's Swift core wrapper loads a private framework with `dlopen(RTLD_NOW | RTLD_LOCAL)`, resolves its C ABI with `dlsym`, and keeps the handle alive.
3. Switch creates a session only after its Metal surface has a window and non-zero drawable size. Its SwiftUI player stops the session on disappearance.
4. Texel's libretro hardware-rendering header is a separate Vulkan/MoltenVK path. XeniOS already has a native Metal graphics backend, so the XeniOS adapter must not route it through Texel's libretro Vulkan presenter.

## Verified XeniOS host contract

At the pinned XeniOS commit, `IOSWindowedAppContext` exposes non-owning `set_metal_view(UIView*)` and `set_view_controller(UIViewController*)` setters. The existing C ABI bridge uses those setters before creating `xe::ui::Window`. Its setup sequence is `Emulator::Setup`, `MountStandardDrives`, then `SetupSubsystems`; title launch uses `Emulator::LaunchPath`.

This makes the narrow initial surface contract concrete: a Texel-owned UIView backed directly by CAMetalLayer plus the hosting UIViewController. Texel must keep both alive until detach. The C++ bridge must never own or release UIKit objects.

## First Swift adapter files

- `XeniOSSurfaceView.swift`: Texel-owned UIView with a direct CAMetalLayer, following Texel's Wii U surface pattern.
- `XeniOSCore.swift`: Swift owner for the opaque C ABI session, following Texel's CemuCore dynamic-framework loading pattern. It validates ABI version 3 and exposes attach, initialize, launch, stop, and destroy.

The expected framework location in this scaffold is `PrivateFrameworks/XeniOS.framework/XeniOS`. The current CI engine-link probe does not yet package that framework, so the Swift wrapper cannot be used in the app until the engine build produces and embeds it.

## Remaining integration gates

1. **Framework packaging:** build the engine bridge as an iOS framework or equivalent loadable binary and embed it in Texel.
2. **Target wiring:** add these Swift files and the C++ bridge/framework to Texel's actual Xcode target.
3. **Host lifecycle:** obtain the actual host UIViewController from a SwiftUI UIViewControllerRepresentable, attach only after the surface is in a window, and serialize stop/destroy before view removal.
4. **Input:** replace the current empty Xenia InputDriver factory with a real GameController/touch mapping.
5. **Audio:** validate PHASEAudioSystem session coexistence with Texel's audio ownership.
6. **Runtime:** test drawable resize, orientation, background/foreground, repeated launch/exit, frame presentation, sound, and input on device.
7. **JIT:** separately validate the CPU backend on the target iOS version. A successful compile/link does not prove JIT works.

No ROMs, firmware, keys, game images, or pairing data are included.

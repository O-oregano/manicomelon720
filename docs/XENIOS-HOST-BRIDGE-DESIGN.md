# XeniOS host bridge design for Texel

Status: design only. No XeniOS runtime is linked into Texel yet.

## Evidence from the pinned XeniOS source

The engine-subsystem probe for XeniOS source commit `a33ac19160b56baf169011eba1f8e5e119e029f7` built the following CMake targets for iOS arm64 / iOS 26.0:

- `xenia-base`, `xenia-core`
- `xenia-cpu`, `xenia-cpu-backend-a64`
- `xenia-gpu`, `xenia-gpu-metal`
- `xenia-kernel`, `xenia-apu`, `xenia-apu-phase`, `xenia-apu-voice-apple`
- `xenia-hid`, `xenia-hid-touch`
- `xenia-patcher`, `xenia-vfs`

The probe compiled these targets individually. It did **not** link the complete dependency closure into a reusable library and did not boot a title.

Source inspection establishes two important boundaries:

1. `src/xenia/app/CMakeLists.txt` returns early for iOS after including `cmake/ios/App.cmake`. The iOS app target is therefore not the same build path as the non-iOS `xenia-app` executable.
2. `src/xenia/ui/ios/CMakeLists.txt` defines `xenia-ui-ios`, a large UIKit application layer containing the app delegate, launcher, settings, game windows, and lifecycle. `src/xenia/ui/ios/app/windowed_app_main_ios.mm` owns `main()` and calls `UIApplicationMain`.

Texel must remain the host application. The XeniOS app entry point, app delegate, launcher, and UIKit application shell must not be embedded or started from the Texel process.

## Proposed boundary

Build a separate static engine target from the XeniOS engine libraries and a small Objective-C++ adapter. The adapter must own an opaque C++ session object and expose only a stable C ABI to Swift.

The C ABI must not expose C++ classes, STL containers, exceptions, Objective-C objects, or XeniOS internal headers to Swift.

Proposed first-pass header shape (not implemented yet):

```c
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct xe_host_session xe_host_session;

typedef enum xe_host_result {
  XE_HOST_OK = 0,
  XE_HOST_INVALID_ARGUMENT = 1,
  XE_HOST_NOT_READY = 2,
  XE_HOST_INIT_FAILED = 3,
  XE_HOST_RUNTIME_FAILED = 4
} xe_host_result;

uint32_t xe_host_abi_version(void);
xe_host_result xe_host_session_create(
    const char *storage_path,
    const char *content_path,
    const char *cache_path,
    xe_host_session **out_session);
void xe_host_session_destroy(xe_host_session *session);
xe_host_result xe_host_session_prepare(xe_host_session *session);
xe_host_result xe_host_session_load_path(
    xe_host_session *session, const char *game_path);
xe_host_result xe_host_session_stop(xe_host_session *session);

#ifdef __cplusplus
}
#endif
```

This is a design sketch, not a claim that these functions already exist. GPU surface attachment, audio output, controller input, JIT readiness, and asynchronous status/error callbacks still need a reviewed contract before implementation.

## Lifecycle and threading rules

- Create and destroy the session on a controlled host-owned lifecycle; destruction must join any XeniOS worker threads before releasing state.
- Never call UIKit or Texel UI APIs from XeniOS worker threads.
- Keep GPU presentation behind a dedicated host adapter. The current XeniOS Metal renderer expects its own iOS window/surface abstractions; compiling `xenia-gpu-metal` alone does not prove it can render into Texel's view.
- Audio and HID must be injected through host-owned adapters rather than constructing the XeniOS launcher.
- Marshal callbacks to the Texel main thread and define cancellation/teardown behavior before exposing asynchronous boot.
- Keep all filesystem paths inside the app's sandbox and never bundle proprietary Xbox firmware, keys, game images, or user content.
- Treat JIT as a runtime capability gate. A successful arm64 build does not establish that JIT is available on a particular iOS installation.

## Required next validation gates

1. **Link probe:** link the full engine dependency closure into a static archive or test host without linking `xenia-ui-ios`, `windowed_app_main_ios.mm`, or another `main()`.
2. **ABI smoke test:** compile a tiny Objective-C++ host that includes only the C header, creates a session, checks ABI version, and destroys it without loading a game.
3. **Lifecycle test:** verify repeated create/prepare/stop/destroy cycles and error propagation.
4. **Metal host test:** prove that a Texel-owned Metal surface can be attached and presented without starting XeniOS's UIKit app.
5. **Runtime test:** only after the previous gates pass, test a legally obtained user-provided game image on device with an explicitly verified JIT path.

## Current conclusion

The source layout supports an engine/host separation in principle, but the successful probe is only a compile milestone. The next implementation should be a minimal host target and ABI smoke test, not a merge of the standalone XeniOS app into Texel.

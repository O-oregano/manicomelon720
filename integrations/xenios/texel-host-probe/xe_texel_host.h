#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct xe_texel_session xe_texel_session;

typedef enum xe_texel_result {
  XE_TEXEL_OK = 0,
  XE_TEXEL_INVALID_ARGUMENT = 1,
  XE_TEXEL_ALLOCATION_FAILED = 2,
  XE_TEXEL_INIT_FAILED = 3,
  XE_TEXEL_HOST_VIEW_FAILED = 4,
  XE_TEXEL_INVALID_STATE = 5,
  XE_TEXEL_SUBSYSTEM_INIT_FAILED = 6,
  XE_TEXEL_LAUNCH_FAILED = 7
} xe_texel_result;

uint32_t xe_texel_abi_version(void);
xe_texel_result xe_texel_session_create(
    const char* command_line,
    const char* storage_path,
    const char* content_path,
    const char* cache_path,
    xe_texel_session** out_session);

// Attach a Texel-owned UIView backed by CAMetalLayer and its view controller.
// Both pointers remain owned by Texel and must stay alive until detach.
// Call on the UIKit main thread. This opens XeniOS' native iOS window adapter.
xe_texel_result xe_texel_session_attach_ios_view(
    xe_texel_session* session, void* metal_view, void* view_controller);

// Initialize XeniOS' CPU, VFS, kernel, Metal and PHASE audio subsystems.
// Call after attaching the view. use_interpreter=0 selects the ARM64 CPU backend.
xe_texel_result xe_texel_session_initialize(
    xe_texel_session* session, uint8_t use_interpreter);

// Launch an Xbox title from a path in Texel's accessible storage.
// Forward a UIKit layout change (rotation / resize) to XeniOS' iOSWindow.
// Call on the UIKit main thread while the view is attached.
xe_texel_result xe_texel_session_layout_changed(xe_texel_session* session);

xe_texel_result xe_texel_session_launch_path(
    xe_texel_session* session, const char* game_path);

// Call on the UIKit main thread before the host view is removed or released.
xe_texel_result xe_texel_session_detach_ios_view(xe_texel_session* session);

void xe_texel_session_destroy(xe_texel_session* session);

#ifdef __cplusplus
}
#endif

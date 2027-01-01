#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct xe_texel_session xe_texel_session;

typedef enum xe_texel_launch_platform {
  XE_TEXEL_PLATFORM_AUTO = 0,
  XE_TEXEL_PLATFORM_XBOX_ORIGINAL = 1,
  XE_TEXEL_PLATFORM_XBOX_360 = 2
} xe_texel_launch_platform;

typedef enum xe_texel_result {
  XE_TEXEL_OK = 0,
  XE_TEXEL_INVALID_ARGUMENT = 1,
  XE_TEXEL_ALLOCATION_FAILED = 2,
  XE_TEXEL_INIT_FAILED = 3,
  XE_TEXEL_HOST_VIEW_FAILED = 4,
  XE_TEXEL_INVALID_STATE = 5,
  XE_TEXEL_SUBSYSTEM_INIT_FAILED = 6,
  XE_TEXEL_LAUNCH_FAILED = 7,
  XE_TEXEL_OPERATION_FAILED = 8,
  XE_TEXEL_CANCELLED = 9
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
// Notify XeniOS that the host UIViewController completed a bounds/layout change.
xe_texel_result xe_texel_session_notify_layout_changed(xe_texel_session* session);

// Initialize XeniOS' CPU, VFS, kernel, Metal and PHASE audio subsystems.
// Call after attaching the view. use_interpreter=0 selects the ARM64 CPU backend.
xe_texel_result xe_texel_session_initialize(
    xe_texel_session* session, uint8_t use_interpreter);

// Launch an Xbox title from a path in Texel's accessible storage.
xe_texel_result xe_texel_session_launch_path(
    xe_texel_session* session, const char* game_path);
// Preferred entry point: forwards Texel's selected GameSystem to XeniOS.
// AUTO preserves XeniOS signature-based detection; Xbox hints are explicit.
xe_texel_result xe_texel_session_launch_path_for_platform(
    xe_texel_session* session, const char* game_path, uint8_t platform);

// Native XeniOS in-game menu and Texel host pause controls. Call menu methods on UIKit's main thread.
xe_texel_result xe_texel_session_show_xbox_menu(xe_texel_session* session);
xe_texel_result xe_texel_session_hide_xbox_menu(xe_texel_session* session);
xe_texel_result xe_texel_session_set_user_paused(xe_texel_session* session, uint8_t paused);

// Call on the UIKit main thread before the host view is removed or released.
xe_texel_result xe_texel_session_detach_ios_view(xe_texel_session* session);

// Checked destroy only frees the session after view detachment succeeds.
xe_texel_result xe_texel_session_destroy_checked(xe_texel_session* session);
// Backward-compatible wrapper; leaves the session allocated if detachment fails.
void xe_texel_session_destroy(xe_texel_session* session);

// XeFu management for original Xbox compatibility files. The install API reuses
// XeniOS' official installer and accepts security-scoped file URLs from the iOS picker.
typedef struct xe_texel_xefu_install xe_texel_xefu_install;
typedef void (*xe_texel_xefu_progress_callback)(int32_t percent, void* context);
typedef void (*xe_texel_xefu_completion_callback)(int32_t result, void* context);

// Sets the storage root used by XeniOS before XeFu management.
xe_texel_result xe_texel_xefu_set_storage_root(const char* storage_path);
// Returns whether an installed launcher can currently start original Xbox games.
uint8_t xe_texel_xefu_is_ready(void);
// Returns whether the XeFu folder contains xbox.xex or at least one XeFu launcher.
uint8_t xe_texel_xefu_is_installed(void);
// Recursive size in bytes; call off the main thread.
uint64_t xe_texel_xefu_installed_size(void);
// Removes only XeniOS' XeFu compatibility folder.
uint8_t xe_texel_xefu_remove(void);
// Starts the official asynchronous installer. Paths are local file-system paths
// returned by UIDocumentPicker; XeniOS opens their security scopes for the copy.
// Result: 0 success, 1 cancelled, 2 invalid XeFu selection, 3 copy/install failure.
xe_texel_xefu_install* xe_texel_xefu_install_paths(
    const char* const* paths, uint32_t path_count,
    xe_texel_xefu_progress_callback progress_callback,
    xe_texel_xefu_completion_callback completion_callback, void* callback_context);
void xe_texel_xefu_cancel_install(xe_texel_xefu_install* install);
void xe_texel_xefu_release_install(xe_texel_xefu_install* install);

typedef void (*xe_texel_zar_progress_callback)(
    uint64_t bytes_written, uint64_t total_bytes, uint32_t files_written,
    const char* current_path, uint8_t finalizing, void* context);
typedef uint8_t (*xe_texel_zar_cancel_callback)(void* context);

// These functions reuse XeniOS' native ZAR converter. Run estimate/convert
// off the UIKit main thread. Supported inputs are determined by XeniOS'
// converter (ISO, XContent packages, and extracted game directories).
xe_texel_result xe_texel_zar_estimate_path(
    const char* source_path, const char* output_path,
    uint64_t* out_input_bytes, uint64_t* out_estimated_output_bytes,
    char* error_message, uint64_t error_message_capacity);
xe_texel_result xe_texel_zar_convert_path(
    const char* source_path, const char* output_path,
    xe_texel_zar_progress_callback progress_callback,
    xe_texel_zar_cancel_callback cancel_callback, void* callback_context,
    uint32_t* out_files_written, uint64_t* out_bytes_written,
    uint64_t* out_total_bytes, uint8_t* out_storage_full,
    char* error_message, uint64_t error_message_capacity);
xe_texel_result xe_texel_zar_validate_archive(
    const char* archive_path, uint8_t* out_valid,
    char* error_message, uint64_t error_message_capacity);

#ifdef __cplusplus
}
#endif

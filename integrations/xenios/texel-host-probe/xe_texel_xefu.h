#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct xe_texel_xefu_info {
  uint8_t installed;
  uint8_t has_automatic;
  uint16_t reserved;
  uint32_t launcher_count;
  uint64_t size;
} xe_texel_xefu_info;

typedef void (*xe_texel_xefu_progress_callback)(void* context, int32_t percent);
typedef void (*xe_texel_xefu_completion_callback)(void* context, int32_t result);

// Result values match xe::ui::IOSXeFuResult: success, cancelled, invalid files, copy failed.
enum {
  XE_TEXEL_XEFU_SUCCESS = 0,
  XE_TEXEL_XEFU_CANCELLED = 1,
  XE_TEXEL_XEFU_NOT_XEFU = 2,
  XE_TEXEL_XEFU_COPY_FAILED = 3,
  XE_TEXEL_XEFU_BUSY = 4
};

// Set the same persistent root passed to xe_texel_session_create. XeFu lives in <root>/xefu.
int32_t xe_texel_xefu_set_storage_root(const char* storage_root);
int32_t xe_texel_xefu_read_info(xe_texel_xefu_info* info_out);

// Present XeniOS' native Files picker from a Texel-owned UIViewController.
// Must be called on the UIKit main thread. Progress and completion callbacks run on main.
int32_t xe_texel_xefu_present_picker(
    void* presenter_view_controller,
    xe_texel_xefu_progress_callback progress,
    xe_texel_xefu_completion_callback completion,
    void* context);

// Request cancellation of the active copy operation. Safe to call from the main thread.
void xe_texel_xefu_cancel_install(void);

#ifdef __cplusplus
}
#endif

#include "xe_texel_host.h"

int main() {
  if (xe_texel_abi_version() != 3) return 1;

  xe_texel_session* session = nullptr;
  if (xe_texel_session_create("", "/tmp/xe-host-storage",
                              "/tmp/xe-host-content", "/tmp/xe-host-cache",
                              &session) != XE_TEXEL_OK ||
      !session) {
    return 2;
  }

  // UIKit objects are unavailable in this headless CI smoke test. Validate
  // argument guards and the no-window detach path without faking a view.
  if (xe_texel_session_attach_ios_view(session, nullptr, nullptr) !=
      XE_TEXEL_INVALID_ARGUMENT) {
    return 3;
  }
  if (xe_texel_session_initialize(nullptr, 0) != XE_TEXEL_INVALID_ARGUMENT) {
    return 4;
  }
  if (xe_texel_session_launch_path(nullptr, "/tmp/game.iso") !=
      XE_TEXEL_INVALID_ARGUMENT) {
    return 5;
  }
  if (xe_texel_session_detach_ios_view(session) != XE_TEXEL_OK) {
    return 6;
  }

  xe_texel_session_destroy(session);
  return 0;
}

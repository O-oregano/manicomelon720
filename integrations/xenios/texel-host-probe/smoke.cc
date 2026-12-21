#include "xe_texel_host.h"

int main() {
  if (xe_texel_abi_version() != 1) return 1;
  xe_texel_session* session = nullptr;
  const xe_texel_result result = xe_texel_session_create(
      "", "/tmp/xe-host-storage", "/tmp/xe-host-content",
      "/tmp/xe-host-cache", &session);
  if (result != XE_TEXEL_OK || !session) return 2;
  xe_texel_session_destroy(session);
  return 0;
}

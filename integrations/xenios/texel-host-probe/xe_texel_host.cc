#include "xe_texel_host.h"

#include <filesystem>
#include <memory>
#include <new>
#include <string>

#include "xenia/emulator.h"

struct xe_texel_session {
  std::unique_ptr<xe::Emulator> emulator;
};

extern "C" uint32_t xe_texel_abi_version(void) { return 1; }

extern "C" xe_texel_result xe_texel_session_create(
    const char* command_line, const char* storage_path,
    const char* content_path, const char* cache_path,
    xe_texel_session** out_session) {
  if (!storage_path || !content_path || !cache_path || !out_session) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  *out_session = nullptr;
  try {
    auto session = std::make_unique<xe_texel_session>();
    session->emulator = std::make_unique<xe::Emulator>(
        std::filesystem::path(command_line ? command_line : ""),
        std::filesystem::path(storage_path),
        std::filesystem::path(content_path),
        std::filesystem::path(cache_path));
    *out_session = session.release();
    return XE_TEXEL_OK;
  } catch (const std::bad_alloc&) {
    return XE_TEXEL_ALLOCATION_FAILED;
  } catch (...) {
    return XE_TEXEL_INIT_FAILED;
  }
}

extern "C" void xe_texel_session_destroy(xe_texel_session* session) {
  delete session;
}

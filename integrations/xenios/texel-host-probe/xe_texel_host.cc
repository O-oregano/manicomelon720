#include "xe_texel_host.h"

#include <filesystem>
#include <memory>
#include <new>

#include "xenia/emulator.h"
#include "xenia/ui/ios/app/windowed_app_context_ios.h"
#include "xenia/ui/window.h"

struct xe_texel_session {
  // Declaration order matters: window is destroyed before its app context.
  xe::ui::IOSWindowedAppContext ios_context;
  std::unique_ptr<xe::ui::Window> display_window;
  std::unique_ptr<xe::Emulator> emulator;
};

extern "C" uint32_t xe_texel_abi_version(void) { return 2; }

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

extern "C" xe_texel_result xe_texel_session_attach_ios_view(
    xe_texel_session* session, void* metal_view, void* view_controller) {
  if (!session || !metal_view || !view_controller) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  if (session->display_window) {
    return XE_TEXEL_INVALID_STATE;
  }
  try {
    // UIKit owns these objects. The context only keeps non-owning references.
    session->ios_context.set_metal_view(static_cast<UIView*>(metal_view));
    session->ios_context.set_view_controller(
        static_cast<UIViewController*>(view_controller));
    session->display_window =
        xe::ui::Window::Create(session->ios_context, "Texel XeniOS", 1280, 720);
    if (!session->display_window || !session->display_window->Open() ||
        session->display_window->phase() != xe::ui::Window::Phase::kOpen) {
      session->display_window.reset();
      session->ios_context.set_metal_view(nullptr);
      session->ios_context.set_view_controller(nullptr);
      return XE_TEXEL_HOST_VIEW_FAILED;
    }
    return XE_TEXEL_OK;
  } catch (const std::bad_alloc&) {
    session->display_window.reset();
    session->ios_context.set_metal_view(nullptr);
    session->ios_context.set_view_controller(nullptr);
    return XE_TEXEL_ALLOCATION_FAILED;
  } catch (...) {
    session->display_window.reset();
    session->ios_context.set_metal_view(nullptr);
    session->ios_context.set_view_controller(nullptr);
    return XE_TEXEL_HOST_VIEW_FAILED;
  }
}

extern "C" xe_texel_result xe_texel_session_detach_ios_view(
    xe_texel_session* session) {
  if (!session) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  if (!session->display_window) {
    return XE_TEXEL_OK;
  }
  try {
    if (session->display_window->phase() == xe::ui::Window::Phase::kOpen) {
      session->display_window->RequestClose();
    }
    session->display_window.reset();
    session->ios_context.set_metal_view(nullptr);
    session->ios_context.set_view_controller(nullptr);
    return XE_TEXEL_OK;
  } catch (...) {
    return XE_TEXEL_HOST_VIEW_FAILED;
  }
}

extern "C" void xe_texel_session_destroy(xe_texel_session* session) {
  if (!session) {
    return;
  }
  xe_texel_session_detach_ios_view(session);
  delete session;
}

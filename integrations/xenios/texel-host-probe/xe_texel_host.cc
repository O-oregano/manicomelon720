#include "xe_texel_host.h"

#include <filesystem>
#include <memory>
#include <new>
#include <string>
#include <vector>

#include "xenia/apu/phase/phase_audio_system.h"
#include "xenia/base/cvar.h"
#include "xenia/emulator.h"
#include "xenia/gpu/metal/metal_graphics_system.h"
#include "xenia/hid/input_driver.h"
#include "xenia/hid/touch/touch_hid_ios.h"
#include "xenia/ui/ios/app/windowed_app_context_ios.h"
#include "xenia/ui/window.h"

extern "C" void TexelIOSWindowDiagnosticCString(const char* event,
                                                 const char* detail);

DEFINE_path(storage_root, "", "Root storage path for XeniOS host services", "Storage");
DEFINE_transient_bool(portable, false, "Use portable storage paths", "General");

extern "C" void* xe_texel_touch_host_attach(
    xe::ui::IOSWindowedAppContext* context, void* metal_view,
    void* view_controller);
extern "C" void xe_texel_touch_host_detach(
    void* touch_host, xe::ui::IOSWindowedAppContext* context);

struct xe_texel_session {
  // UIKit's touch model and overlay outlive the input driver and emulator.
  xe::ui::IOSWindowedAppContext ios_context;
  void* touch_host = nullptr;
  std::unique_ptr<xe::ui::Window> display_window;
  std::unique_ptr<xe::Emulator> emulator;
  bool initialized = false;
};

extern "C" uint32_t xe_texel_abi_version(void) { return 3; }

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
  if (session->display_window || session->initialized || session->touch_host) {
    return XE_TEXEL_INVALID_STATE;
  }
  try {
    TexelIOSWindowDiagnosticCString("xenios_view_attach_begin",
                                     "Attaching Texel-owned iOS view");
    session->ios_context.set_metal_view(static_cast<UIView*>(metal_view));
    session->ios_context.set_view_controller(
        static_cast<UIViewController*>(view_controller));
    session->touch_host = xe_texel_touch_host_attach(
        &session->ios_context, metal_view, view_controller);
    if (!session->touch_host) {
      TexelIOSWindowDiagnosticCString("xenios_touch_host_attach_failed",
                                       "Touch host attach returned null");
      session->ios_context.set_metal_view(nullptr);
      session->ios_context.set_view_controller(nullptr);
      return XE_TEXEL_HOST_VIEW_FAILED;
    }
    session->display_window =
        xe::ui::Window::Create(session->ios_context, "Texel XeniOS", 1280, 720);
    if (!session->display_window || !session->display_window->Open() ||
        session->display_window->phase() != xe::ui::Window::Phase::kOpen) {
      TexelIOSWindowDiagnosticCString("xenios_window_open_failed",
                                       "iOS window did not reach the open phase");
      session->display_window.reset();
      xe_texel_touch_host_detach(session->touch_host, &session->ios_context);
      session->touch_host = nullptr;
      session->ios_context.set_metal_view(nullptr);
      session->ios_context.set_view_controller(nullptr);
      return XE_TEXEL_HOST_VIEW_FAILED;
    }
    TexelIOSWindowDiagnosticCString("xenios_view_attach_complete",
                                     "iOS window opened");
    return XE_TEXEL_OK;
  } catch (const std::bad_alloc&) {
    TexelIOSWindowDiagnosticCString("xenios_view_attach_allocation_exception",
                                     "Allocation failed during view attach");
    session->display_window.reset();
    if (session->touch_host) {
      xe_texel_touch_host_detach(session->touch_host, &session->ios_context);
      session->touch_host = nullptr;
    }
    session->ios_context.set_metal_view(nullptr);
    session->ios_context.set_view_controller(nullptr);
    return XE_TEXEL_ALLOCATION_FAILED;
  } catch (...) {
    TexelIOSWindowDiagnosticCString("xenios_view_attach_exception",
                                     "Unknown exception during view attach");
    session->display_window.reset();
    if (session->touch_host) {
      xe_texel_touch_host_detach(session->touch_host, &session->ios_context);
      session->touch_host = nullptr;
    }
    session->ios_context.set_metal_view(nullptr);
    session->ios_context.set_view_controller(nullptr);
    return XE_TEXEL_HOST_VIEW_FAILED;
  }
}

extern "C" xe_texel_result xe_texel_session_initialize(
    xe_texel_session* session, uint8_t use_interpreter) {
  if (!session) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  if (!session->emulator || !session->display_window ||
      session->display_window->phase() != xe::ui::Window::Phase::kOpen ||
      session->initialized || !session->touch_host) {
    return XE_TEXEL_INVALID_STATE;
  }

  try {
    TexelIOSWindowDiagnosticCString("xenios_emulator_setup_begin",
                                     "Emulator::Setup entered");
    const xe::X_STATUS setup_status = session->emulator->Setup(
        session->display_window.get(), nullptr, true,
        [](xe::cpu::Processor* processor) {
          return std::make_unique<xe::apu::phase::PHASEAudioSystem>(processor);
        },
        []() {
          return std::make_unique<xe::gpu::metal::MetalGraphicsSystem>();
        },
        [](xe::ui::Window* window) {
          std::vector<std::unique_ptr<xe::hid::InputDriver>> drivers;
          drivers.push_back(xe::hid::touch::Create(window, 0));
          TexelIOSWindowDiagnosticCString("xenios_touch_input_driver_created",
                                           "Registered iOS touch composite driver");
          return drivers;
        },
        use_interpreter != 0);
    if (XFAILED(setup_status)) {
      TexelIOSWindowDiagnosticCString("xenios_emulator_setup_failed",
                                       "Emulator::Setup returned failure");
      session->emulator->Shutdown();
      return XE_TEXEL_INIT_FAILED;
    }
    TexelIOSWindowDiagnosticCString("xenios_emulator_setup_complete",
                                     "Emulator::Setup returned success");

    session->emulator->MountStandardDrives();
    TexelIOSWindowDiagnosticCString("xenios_subsystems_setup_begin",
                                     "Emulator::SetupSubsystems entered");
    const xe::X_STATUS subsystem_status = session->emulator->SetupSubsystems();
    if (XFAILED(subsystem_status)) {
      TexelIOSWindowDiagnosticCString("xenios_subsystems_setup_failed",
                                       "SetupSubsystems returned failure");
      session->emulator->Shutdown();
      return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
    }
    TexelIOSWindowDiagnosticCString("xenios_subsystems_setup_complete",
                                     "SetupSubsystems returned success");

    // Emulator::SetupSubsystems creates the graphics presenter, but unlike
    // XeniOS' native iOS launcher this standalone host bridge must explicitly
    // attach it to the already-open display window. Without this, Window's
    // presenter_ stays null and every display-link paint is discarded.
    auto* graphics_system = session->emulator->graphics_system();
    auto* presenter = graphics_system ? graphics_system->presenter() : nullptr;
    if (!presenter) {
      TexelIOSWindowDiagnosticCString("xenios_presenter_missing",
                                       "Graphics system returned no presenter");
      session->emulator->Shutdown();
      return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
    }
    TexelIOSWindowDiagnosticCString("xenios_presenter_attach_begin",
                                     "Attaching presenter synchronously to iOS window");
    const bool presenter_attached =
        session->ios_context.CallInUIThreadSynchronous([session, presenter]() {
          if (session->display_window) {
            session->display_window->SetPresenter(presenter);
          }
        });
    if (!presenter_attached) {
      TexelIOSWindowDiagnosticCString("xenios_presenter_attach_failed",
                                       "UI-thread presenter attachment failed");
      session->emulator->Shutdown();
      return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
    }
    TexelIOSWindowDiagnosticCString("xenios_presenter_attach_complete",
                                     "Presenter attached to iOS window");

    session->initialized = true;
    TexelIOSWindowDiagnosticCString("xenios_initialize_complete",
                                     "XeniOS initialization returned success");
    return XE_TEXEL_OK;
  } catch (const std::bad_alloc&) {
    TexelIOSWindowDiagnosticCString("xenios_initialize_allocation_exception",
                                     "Allocation failed during initialization");
    session->emulator->Shutdown();
    return XE_TEXEL_ALLOCATION_FAILED;
  } catch (...) {
    TexelIOSWindowDiagnosticCString("xenios_initialize_exception",
                                     "Unknown exception during initialization");
    session->emulator->Shutdown();
    return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
  }
}

extern "C" xe_texel_result xe_texel_session_launch_path(
    xe_texel_session* session, const char* game_path) {
  if (!session || !game_path || !game_path[0]) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  if (!session->initialized || !session->emulator) {
    return XE_TEXEL_INVALID_STATE;
  }
  try {
    TexelIOSWindowDiagnosticCString("xenios_launch_path_begin",
                                     "Emulator::LaunchPath entered");
    const xe::X_STATUS status = session->emulator->LaunchPath(game_path);
    TexelIOSWindowDiagnosticCString(
        XSUCCEEDED(status) ? "xenios_launch_path_accepted"
                           : "xenios_launch_path_failed",
        ("LaunchPath status=" + std::to_string(static_cast<int>(status))).c_str());
    return XSUCCEEDED(status)
               ? XE_TEXEL_OK
               : XE_TEXEL_LAUNCH_FAILED;
  } catch (...) {
    TexelIOSWindowDiagnosticCString("xenios_launch_path_exception",
                                     "Unknown exception during LaunchPath");
    return XE_TEXEL_LAUNCH_FAILED;
  }
}

extern "C" xe_texel_result xe_texel_session_detach_ios_view(
    xe_texel_session* session) {
  if (!session) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  if (session->emulator && session->initialized) {
    session->emulator->Shutdown();
    session->initialized = false;
  }
  if (session->display_window) {
    try {
      if (session->display_window->phase() == xe::ui::Window::Phase::kOpen) {
        session->display_window->RequestClose();
      }
      session->display_window.reset();
    } catch (...) {
      return XE_TEXEL_HOST_VIEW_FAILED;
    }
  }
  if (session->touch_host) {
    xe_texel_touch_host_detach(session->touch_host, &session->ios_context);
    session->touch_host = nullptr;
  }
  session->ios_context.set_metal_view(nullptr);
  session->ios_context.set_view_controller(nullptr);
  return XE_TEXEL_OK;
}

extern "C" void xe_texel_session_destroy(xe_texel_session* session) {
  if (!session) {
    return;
  }
  xe_texel_session_detach_ios_view(session);
  delete session;
}

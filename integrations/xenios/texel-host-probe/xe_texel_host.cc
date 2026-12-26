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

extern "C" void TexelIOSStartupDiagnosticCString(const char* event,
                                                 const char* detail);

DEFINE_path(storage_root, "", "Root storage path for XeniOS host services", "Storage");
DEFINE_transient_bool(portable, false, "Use portable storage paths", "General");

namespace xe::hid::texel {
std::unique_ptr<InputDriver> CreateAppleGameControllerDriver(
    xe::ui::Window* window, size_t z_order);
}

// Keep Apple GameController and the existing SDL/touch driver in one
// InputDriver. Apple devices take precedence; SDL and touch remain the fallback.
namespace {
using xe::X_STATUS;
using xe::X_RESULT;

class TexelIOSInputDriver final : public xe::hid::InputDriver {
 public:
  TexelIOSInputDriver(xe::ui::Window* window, size_t z_order)
      : InputDriver(window, z_order),
        apple_(xe::hid::texel::CreateAppleGameControllerDriver(window, z_order)),
        fallback_(xe::hid::touch::Create(window, z_order)) {}

  xe::X_STATUS Setup() override {
    if (apple_ && XFAILED(apple_->Setup())) apple_.reset();
    if (apple_) apple_->set_devices_changed_callback([this]() { NotifyDevicesChanged(); });
    if (fallback_ && XFAILED(fallback_->Setup())) fallback_.reset();
    if (fallback_) fallback_->set_devices_changed_callback([this]() { NotifyDevicesChanged(); });
    return fallback_ || apple_ ? X_STATUS_SUCCESS : X_STATUS_UNSUCCESSFUL;
  }

  xe::hid::InputType GetInputType() const override {
    return xe::hid::InputType::Controller;
  }

  std::vector<xe::hid::InputDeviceInfo> EnumerateDevices() override {
    auto devices = apple_ ? apple_->EnumerateDevices()
                          : std::vector<xe::hid::InputDeviceInfo>{};
    if (!devices.empty()) return devices;
    return fallback_ ? fallback_->EnumerateDevices()
                     : std::vector<xe::hid::InputDeviceInfo>{};
  }

  xe::X_RESULT GetCapabilities(uint32_t slot, uint32_t flags,
                               xe::hid::X_INPUT_CAPABILITIES* caps) override {
    return IsAppleSlot(slot) && apple_
        ? apple_->GetCapabilities(slot, flags, caps)
        : (fallback_ ? fallback_->GetCapabilities(slot, flags, caps)
                     : X_ERROR_DEVICE_NOT_CONNECTED);
  }
  xe::X_RESULT GetState(uint32_t slot, xe::hid::X_INPUT_STATE* state) override {
    return IsAppleSlot(slot) && apple_
        ? apple_->GetState(slot, state)
        : (fallback_ ? fallback_->GetState(slot, state)
                     : X_ERROR_DEVICE_NOT_CONNECTED);
  }
  xe::X_RESULT SetState(uint32_t slot, xe::hid::X_INPUT_VIBRATION* vibration) override {
    return IsAppleSlot(slot) && apple_
        ? apple_->SetState(slot, vibration)
        : (fallback_ ? fallback_->SetState(slot, vibration)
                     : X_ERROR_DEVICE_NOT_CONNECTED);
  }
  xe::X_RESULT GetKeystroke(uint32_t slot, uint32_t flags,
                            xe::hid::X_INPUT_KEYSTROKE* key) override {
    return IsAppleSlot(slot) && apple_
        ? apple_->GetKeystroke(slot, flags, key)
        : (fallback_ ? fallback_->GetKeystroke(slot, flags, key)
                     : X_ERROR_DEVICE_NOT_CONNECTED);
  }
  void OnBoundToSlot(uint8_t slot, uint32_t guest_slot) override {
    if (IsAppleSlot(slot) && apple_) apple_->OnBoundToSlot(slot, guest_slot);
    else if (fallback_) fallback_->OnBoundToSlot(slot, guest_slot);
  }
  void OnUnboundFromSlot(uint8_t slot) override {
    if (IsAppleSlot(slot) && apple_) apple_->OnUnboundFromSlot(slot);
    else if (fallback_) fallback_->OnUnboundFromSlot(slot);
  }
  void SetNativeMode(uint8_t slot, bool enabled) override {
    if (IsAppleSlot(slot) && apple_) apple_->SetNativeMode(slot, enabled);
    else if (fallback_) fallback_->SetNativeMode(slot, enabled);
  }
  void ResetKeystrokes() override {
    if (apple_) apple_->ResetKeystrokes();
    if (fallback_) fallback_->ResetKeystrokes();
  }

 private:
  static bool IsAppleSlot(uint32_t slot) { return slot >= 0x80 && slot < 0x84; }
  std::unique_ptr<xe::hid::InputDriver> apple_;
  std::unique_ptr<xe::hid::InputDriver> fallback_;
};
}  // namespace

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
    TexelIOSStartupDiagnosticCString("xenios_view_attach_begin",
                                      "Attaching Texel-owned iOS view");
    session->ios_context.set_metal_view(static_cast<UIView*>(metal_view));
    session->ios_context.set_view_controller(
        static_cast<UIViewController*>(view_controller));
    session->touch_host = xe_texel_touch_host_attach(
        &session->ios_context, metal_view, view_controller);
    if (!session->touch_host) {
      session->ios_context.set_metal_view(nullptr);
      session->ios_context.set_view_controller(nullptr);
      return XE_TEXEL_HOST_VIEW_FAILED;
    }
    session->display_window =
        xe::ui::Window::Create(session->ios_context, "Texel XeniOS", 1280, 720);
    if (!session->display_window || !session->display_window->Open() ||
        session->display_window->phase() != xe::ui::Window::Phase::kOpen) {
      TexelIOSStartupDiagnosticCString("xenios_window_open_failed",
                                        "iOS window did not reach the open phase");
      session->display_window.reset();
      xe_texel_touch_host_detach(session->touch_host, &session->ios_context);
      session->touch_host = nullptr;
      session->ios_context.set_metal_view(nullptr);
      session->ios_context.set_view_controller(nullptr);
      return XE_TEXEL_HOST_VIEW_FAILED;
    }
    TexelIOSStartupDiagnosticCString("xenios_view_attach_complete",
                                      "iOS window opened");
    return XE_TEXEL_OK;
  } catch (const std::bad_alloc&) {
    session->display_window.reset();
    if (session->touch_host) {
      xe_texel_touch_host_detach(session->touch_host, &session->ios_context);
      session->touch_host = nullptr;
    }
    session->ios_context.set_metal_view(nullptr);
    session->ios_context.set_view_controller(nullptr);
    return XE_TEXEL_ALLOCATION_FAILED;
  } catch (...) {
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
    TexelIOSStartupDiagnosticCString("xenios_emulator_setup_begin",
                                      "xe::Emulator::Setup entered");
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
          auto driver = std::make_unique<TexelIOSInputDriver>(window, 0);

          // InputSystem::AddDriver only registers the driver and its change
          // callback; InputSystem::Setup does not invoke InputDriver::Setup.
          // Initialize both native GameController and touch/SDL fallback here,
          // before the InputSystem performs its initial device reconciliation.
          TexelIOSStartupDiagnosticCString("xenios_input_driver_setup_begin",
                                            "Setting up native and fallback input");
          const xe::X_STATUS driver_status = driver->Setup();
          TexelIOSStartupDiagnosticCString(
              XFAILED(driver_status) ? "xenios_input_driver_setup_failed"
                                     : "xenios_input_driver_setup_complete",
              ("input driver status=" +
               std::to_string(static_cast<int>(driver_status))).c_str());
          if (XFAILED(driver_status)) {
            return drivers;
          }

          drivers.push_back(std::move(driver));
          return drivers;
        },
        use_interpreter != 0);
    TexelIOSStartupDiagnosticCString(
        XFAILED(setup_status) ? "xenios_emulator_setup_failed"
                              : "xenios_emulator_setup_complete",
        ("Emulator::Setup status=" +
         std::to_string(static_cast<int>(setup_status))).c_str());
    if (XFAILED(setup_status)) {
      session->emulator->Shutdown();
      return XE_TEXEL_INIT_FAILED;
    }

    session->emulator->MountStandardDrives();
    TexelIOSStartupDiagnosticCString("xenios_subsystems_setup_begin",
                                      "Emulator::SetupSubsystems entered");
    const xe::X_STATUS subsystem_status = session->emulator->SetupSubsystems();
    TexelIOSStartupDiagnosticCString(
        XFAILED(subsystem_status) ? "xenios_subsystems_setup_failed"
                                  : "xenios_subsystems_setup_complete",
        ("SetupSubsystems status=" +
         std::to_string(static_cast<int>(subsystem_status))).c_str());
    if (XFAILED(subsystem_status)) {
      session->emulator->Shutdown();
      return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
    }

    // Emulator::SetupSubsystems creates the graphics presenter, but unlike
    // XeniOS' native iOS launcher this standalone host bridge must explicitly
    // attach it to the already-open display window. Without this, Window's
    // presenter_ stays null and every display-link paint is discarded.
    auto* graphics_system = session->emulator->graphics_system();
    auto* presenter = graphics_system ? graphics_system->presenter() : nullptr;
    if (!presenter) {
      TexelIOSStartupDiagnosticCString("xenios_presenter_missing",
                                        "Graphics system returned no presenter");
      session->emulator->Shutdown();
      return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
    }
    TexelIOSStartupDiagnosticCString("xenios_presenter_attach_begin",
                                      "Synchronously attaching presenter to iOS window");
    const bool presenter_attached =
        session->ios_context.CallInUIThreadSynchronous([session, presenter]() {
          if (session->display_window) {
            session->display_window->SetPresenter(presenter);
          }
        });
    TexelIOSStartupDiagnosticCString(
        presenter_attached ? "xenios_presenter_attach_complete"
                           : "xenios_presenter_attach_failed",
        "CallInUIThreadSynchronous returned");
    if (!presenter_attached) {
      session->emulator->Shutdown();
      return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
    }

    session->initialized = true;
    TexelIOSStartupDiagnosticCString("xenios_initialize_complete",
                                      "XeniOS initialization returned success");
    return XE_TEXEL_OK;
  } catch (const std::bad_alloc&) {
    TexelIOSStartupDiagnosticCString("xenios_initialize_allocation_exception",
                                      "Allocation failed during initialization");
    session->emulator->Shutdown();
    return XE_TEXEL_ALLOCATION_FAILED;
  } catch (...) {
    TexelIOSStartupDiagnosticCString("xenios_initialize_exception",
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
    TexelIOSStartupDiagnosticCString("xenios_launch_path_begin",
                                      "Emulator::LaunchPath entered");
    const xe::X_STATUS launch_status = session->emulator->LaunchPath(game_path);
    TexelIOSStartupDiagnosticCString(
        XSUCCEEDED(launch_status) ? "xenios_launch_path_accepted"
                                  : "xenios_launch_path_failed",
        ("LaunchPath status=" +
         std::to_string(static_cast<int>(launch_status))).c_str());
    return XSUCCEEDED(launch_status) ? XE_TEXEL_OK : XE_TEXEL_LAUNCH_FAILED;
  } catch (...) {
    TexelIOSStartupDiagnosticCString("xenios_launch_path_exception",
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

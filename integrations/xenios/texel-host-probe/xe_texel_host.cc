#include "xe_texel_host.h"

#include <filesystem>
#include <memory>
#include <new>
#include <set>
#include <string>
#include <vector>

#include "xenia/apu/phase/phase_audio_system.h"
#include "xenia/base/cvar.h"
#include "xenia/emulator.h"
#include "xenia/gpu/metal/metal_graphics_system.h"
#include "xenia/hid/input_driver.h"
#include "xenia/hid/touch/touch_hid_ios.h"
#include "xenia/kernel/kernel_state.h"
#include "xenia/kernel/xam/profile_manager.h"
#include "xenia/kernel/xam/xam_state.h"
#include "xenia/ui/ios/app/windowed_app_context_ios.h"
#include "xenia/ui/ios/game/window_ios.h"
#include "xenia/ui/ios/launcher/ios_xefu.h"
#include "xenia/vfs/zar_metadata.h"
#include "xenia/vfs/xbe_metadata.h"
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
extern "C" bool xe_texel_touch_host_prompt_text(
    void* touch_host, const char* title, const char* description,
    const char* default_text, size_t max_length, std::string* text_out,
    bool* cancelled_out);

struct xe_texel_session {
  // UIKit's touch model and overlay outlive the input driver and emulator.
  xe::ui::IOSWindowedAppContext ios_context;
  void* touch_host = nullptr;
  std::unique_ptr<xe::ui::Window> display_window;
  std::unique_ptr<xe::Emulator> emulator;
  bool initialized = false;
};

static xe::kernel::xam::ProfileManager* xe_texel_get_profile_manager(
    xe_texel_session* session) {
  if (!session || !session->emulator || !session->emulator->kernel_state() ||
      !session->emulator->kernel_state()->xam_state()) {
    return nullptr;
  }
  return session->emulator->kernel_state()->xam_state()->profile_manager();
}

static uint64_t xe_texel_create_local_profile(
    xe::kernel::xam::ProfileManager* manager, const std::string& gamertag) {
  if (!manager || !xe::kernel::xam::ProfileManager::IsGamertagValid(gamertag)) {
    return 0;
  }
  std::set<uint64_t> existing;
  for (const auto& [xuid, account] : *manager->GetAccounts()) {
    existing.insert(xuid);
  }
  if (!manager->CreateProfile(gamertag, false)) {
    return 0;
  }
  for (const auto& [xuid, account] : *manager->GetAccounts()) {
    if (!existing.contains(xuid)) {
      return xuid;
    }
  }
  return 0;
}

static bool xe_texel_install_profile_callbacks(xe_texel_session* session) {
  auto* manager = xe_texel_get_profile_manager(session);
  if (!manager) {
    TexelIOSWindowDiagnosticCString(
        "xenios_profile_manager_missing",
        "XAM ProfileManager is unavailable after subsystem setup");
    return false;
  }

  auto& context = session->ios_context;
  context.set_profiles_list_callback([session]() {
    std::vector<xe::ui::IOSProfileSummary> profiles;
    auto* profiles_manager = xe_texel_get_profile_manager(session);
    if (!profiles_manager) {
      return profiles;
    }
    const auto* accounts = profiles_manager->GetAccounts();
    profiles.reserve(accounts->size());
    for (const auto& [xuid, account] : *accounts) {
      xe::ui::IOSProfileSummary summary;
      summary.xuid = xuid;
      summary.gamertag = account.GetGamertagString();
      const uint8_t slot = profiles_manager->GetUserIndexAssignedToProfile(xuid);
      summary.signed_in = slot < xe::XUserMaxUserCount;
      summary.signed_in_slot = slot;
      summary.picture = profiles_manager->GetAccountIcon(xuid);
      profiles.push_back(std::move(summary));
    }
    return profiles;
  });

  context.set_profile_create_callback([session](const std::string& gamertag) {
    return xe_texel_create_local_profile(
        xe_texel_get_profile_manager(session), gamertag);
  });

  context.set_profile_sign_in_callback([session](uint64_t xuid, uint32_t user_index) {
    auto* profiles = xe_texel_get_profile_manager(session);
    if (!profiles || !profiles->GetAccount(xuid)) {
      return false;
    }
    if (user_index == xe::ui::IOSWindowedAppContext::kSignInFromMenu) {
      for (uint8_t slot = 0; slot < xe::XUserMaxUserCount; ++slot) {
        if (profiles->GetProfile(slot)) {
          profiles->Logout(slot, false);
        }
      }
      profiles->Login(xuid, 0, true);
      return profiles->GetProfile(uint8_t(0)) != nullptr;
    }
    const uint8_t slot = user_index < xe::XUserMaxUserCount
                             ? static_cast<uint8_t>(user_index)
                             : uint8_t(0);
    profiles->Login(xuid, slot, true);
    return profiles->GetProfile(slot) != nullptr;
  });

  context.set_profile_delete_callback([session](uint64_t xuid) {
    auto* profiles = xe_texel_get_profile_manager(session);
    if (!profiles || (session->emulator && session->emulator->is_title_open()) ||
        !profiles->GetAccount(xuid)) {
      return false;
    }
    return profiles->DeleteProfile(xuid);
  });
  context.set_title_open_callback([session]() {
    return session->emulator && session->emulator->is_title_open();
  });

  context.set_signin_ui_prompt_callback([session](uint32_t user_index,
                                                   uint32_t users_needed) {
    (void)users_needed;
    auto* profiles = xe_texel_get_profile_manager(session);
    if (!profiles || !session->touch_host) {
      return false;
    }
    const uint8_t slot = user_index < xe::XUserMaxUserCount
                             ? static_cast<uint8_t>(user_index)
                             : uint8_t(0);
    if (profiles->GetProfile(slot)) {
      return true;
    }

    uint64_t selected_xuid = 0;
    const auto* accounts = profiles->GetAccounts();
    if (accounts && !accounts->empty()) {
      selected_xuid = accounts->begin()->first;
    } else {
      std::string gamertag;
      bool cancelled = true;
      if (!xe_texel_touch_host_prompt_text(
              session->touch_host, "Create Xbox 360 profile",
              "Enter a local gamertag for this game.", "Player", 15,
              &gamertag, &cancelled) || cancelled ||
          !xe::kernel::xam::ProfileManager::IsGamertagValid(gamertag)) {
        TexelIOSWindowDiagnosticCString(
            "xenios_profile_creation_cancelled",
            "Local profile creation was cancelled or the gamertag was invalid");
        return false;
      }
      selected_xuid = xe_texel_create_local_profile(profiles, gamertag);
      if (!selected_xuid) {
        TexelIOSWindowDiagnosticCString(
            "xenios_profile_creation_failed",
            "ProfileManager could not create the local profile");
        return false;
      }
      TexelIOSWindowDiagnosticCString(
          "xenios_profile_created",
          "Created persistent local Xbox 360 profile");
    }

    profiles->Login(selected_xuid, slot, true);
    const bool signed_in = profiles->GetProfile(slot) != nullptr;
    TexelIOSWindowDiagnosticCString(
        signed_in ? "xenios_profile_signed_in" : "xenios_profile_signin_failed",
        signed_in ? "Local Xbox 360 profile signed in"
                  : "ProfileManager did not sign in the selected profile");
    return signed_in;
  });

  context.set_profile_services_prepare_callback([session]() {
    if (xe_texel_get_profile_manager(session)) {
      session->ios_context.SetProfileServicesReady(true);
    }
  });
  context.SetProfileServicesReady(true);
  TexelIOSWindowDiagnosticCString(
      "xenios_profile_services_ready",
      "Connected persistent local profile manager and sign-in callbacks");
  return true;
}

extern "C" uint32_t xe_texel_abi_version(void) { return 4; }

extern "C" xe_texel_result xe_texel_session_create(
    const char* command_line, const char* storage_path,
    const char* content_path, const char* cache_path,
    xe_texel_session** out_session) {
  if (!storage_path || !content_path || !cache_path || !out_session) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  *out_session = nullptr;
  try {
    // Keep XeniOS' native XeFu resolver and Texel's persistent emulator data
    // on the same storage root, including when the compatibility installer runs
    // before a game session has been initialized.
    cvars::storage_root = std::filesystem::path(storage_path);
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
    // Texel owns the UIViewController, so explicitly forward its layout changes
    // (including device rotation) into XeniOS' native window sizing path.
    session->ios_context.set_layout_changed_callback([session]() {
      auto* ios_window =
          dynamic_cast<xe::ui::iOSWindow*>(session->display_window.get());
      if (ios_window) {
        ios_window->HandleSizeChange();
      }
    });
    TexelIOSWindowDiagnosticCString("xenios_view_attach_complete",
                                     "iOS window opened; layout callback installed");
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

    if (!xe_texel_install_profile_callbacks(session)) {
      TexelIOSWindowDiagnosticCString(
          "xenios_profile_services_unavailable",
          "XAM initialized, but local profile callbacks could not be installed");
    }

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

// Called on the UIKit main thread whenever Texel's player view lays out.
extern "C" xe_texel_result xe_texel_session_layout_changed(
    xe_texel_session* session) {
  if (!session || !session->display_window) {
    return XE_TEXEL_INVALID_STATE;
  }
  session->ios_context.NotifyLayoutChanged();
  return XE_TEXEL_OK;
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
    const std::filesystem::path launch_path(game_path);
    const std::string extension = launch_path.extension().string();
    if (extension == ".zar" || extension == ".ZAR" ||
        extension == ".xbe" || extension == ".XBE") {
      // Mirror XeniOS' native LaunchPath decision without changing it. This
      // reveals whether a ZAR is being seen as an Xbox 360 archive or an
      // original Xbox archive, and whether the selected XeFu launcher exists
      // under the same storage root used by the emulator session.
      const auto zar_metadata = xe::vfs::ExtractZarMetadata(launch_path);
      const auto xbe_metadata = xe::vfs::ExtractXbeMetadata(launch_path);
      const bool original_xbox = !zar_metadata && xbe_metadata.has_value();
      const uint32_t title_id = xbe_metadata ? xbe_metadata->title_id : 0;
      const xe::ui::IOSXeFuInfo xefu_info = xe::ui::ReadIOSXeFuLaunchers();
      const bool xefu_ready =
          original_xbox && xe::ui::IsIOSXeFuReady(title_id);
      const std::string detail =
          "extension=" + extension +
          "; zar_metadata=" + (zar_metadata ? "present" : "absent") +
          "; xbe_metadata=" + (xbe_metadata ? "present" : "absent") +
          "; route=" + (original_xbox ? "original_xbox_xefu" : "xbox360_disc") +
          "; title_id=" + std::to_string(title_id) +
          "; xefu_path=" + xe::path_to_utf8(xe::ui::IOSXeFuPath()) +
          "; xefu_installed=" + (xefu_info.installed ? "true" : "false") +
          "; xefu_automatic=" + (xefu_info.has_automatic ? "true" : "false") +
          "; xefu_launcher_count=" + std::to_string(xefu_info.launchers.size()) +
          "; xefu_ready=" + (xefu_ready ? "true" : "false");
      TexelIOSWindowDiagnosticCString("xenios_launch_route_probe",
                                       detail.c_str());
    }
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
  session->ios_context.set_layout_changed_callback({});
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

#include "xe_texel_host.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <filesystem>
#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "xenia/apu/phase/phase_audio_system.h"
#include "xenia/base/cvar.h"
#include "xenia/base/threading.h"
#include "xenia/base/string.h"
#include "xenia/emulator.h"
#include "xenia/gpu/metal/metal_graphics_system.h"
#include "xenia/gpu/metal/metal_command_processor.h"
#include "xenia/gpu/gpu_flags.h"
#include "xenia/patcher/patcher.h"
#include "xenia/ui/presenter.h"
#include "xenia/kernel/guest_scheduler.h"
#include "xenia/hid/input_driver.h"
#include "xenia/hid/input_system.h"
#include "xenia/hid/touch/touch_hid_ios.h"
#include "xenia/kernel/kernel_state.h"
#include "xenia/kernel/xthread.h"
#include "xenia/kernel/xam/profile_manager.h"
#include "xenia/kernel/xam/achievement_manager.h"
#include "xenia/kernel/xam/user_tracker.h"
#include "xenia/kernel/xam/xam_state.h"
#include <tuple>
#include "xenia/ui/ios/launcher/zar_converter.h"
#include "xenia/ui/ios/launcher/ios_xefu.h"
#include "xenia/ui/ios/app/windowed_app_context_ios.h"
#include "xenia/ui/window.h"
#include "xenia/ui/ios/game/window_ios.h"

extern "C" void TexelIOSWindowDiagnosticCString(const char* event,
                                                 const char* detail);

DECLARE_string(screen_fill_detail);
DECLARE_bool(present_letterbox);
DECLARE_bool(metal_presenter_use_metalfx);

// Apply a runtime per-title cvar override through XeniOS's public registry.
// The OVERRIDE_* macros require generated cv::cv_* symbols, which are not
// declared by the public DECLARE_* headers used by this host adapter.
template <typename T>
static bool xe_texel_set_game_cvar(const char* name, const T& value) {
  if (!cvar::ConfigVars) return false;
  const auto it = cvar::ConfigVars->find(name);
  if (it == cvar::ConfigVars->end()) return false;
  auto* config_var = dynamic_cast<cvar::ConfigVar<T>*>(it->second);
  if (!config_var) return false;
  config_var->SetGameConfigValue(value);
  return true;
}

DEFINE_path(storage_root, "", "Root storage path for XeniOS host services", "Storage");
DEFINE_transient_bool(portable, false, "Use portable storage paths", "General");

extern "C" void* xe_texel_touch_host_attach(
    xe::ui::IOSWindowedAppContext* context, void* metal_view,
    void* view_controller);
extern "C" void xe_texel_touch_host_detach(
    void* touch_host, xe::ui::IOSWindowedAppContext* context);
extern "C" bool xe_texel_touch_host_show_xbox_menu(void* touch_host);
extern "C" bool xe_texel_touch_host_hide_xbox_menu(void* touch_host);
extern "C" void xe_texel_touch_host_set_game_title(void* touch_host, const char* title, uint32_t title_id);
extern "C" void xe_texel_touch_host_notify_exit_to_library();
extern "C" bool xe_texel_touch_host_prompt_text(
    void* touch_host, const char* title, const char* description,
    const char* default_text, size_t max_length, std::string* text_out,
    bool* cancelled_out);

struct xe_texel_relaunch_request {
  std::string host_path;
  std::string launch_module;
  uint32_t launch_flags = 0;
  std::string launch_data_hex;
  std::string xbox_disc;
  std::string package_path;
};

struct xe_texel_session {
  xe::ui::IOSWindowedAppContext ios_context;
  void* touch_host = nullptr;
  std::unique_ptr<xe::ui::Window> display_window;
  std::unique_ptr<xe::Emulator> emulator;
  std::mutex relaunch_mutex;
  std::condition_variable relaunch_condition;
  std::optional<xe_texel_relaunch_request> queued_relaunch;
  std::thread relaunch_worker;
  std::atomic<bool> relaunch_worker_running{false};
  std::thread title_worker;
  std::atomic<bool> title_worker_running{false};
  std::atomic<bool> title_stop_requested{false};
  std::atomic<uint32_t> title_launch_generation{0};
  std::atomic<bool> relaunch_worker_stop{false};
  std::atomic<bool> relaunch_pending{false};
  std::atomic<bool> relaunch_handoff_accepted{false};
  std::atomic<uint32_t> relaunch_handoff_thread_id{0};
  std::atomic<bool> detach_requested{false};
  bool initialized = false;
  dispatch_queue_t pause_queue = nullptr;
  std::atomic<uint32_t> pause_desired{0};
  std::mutex pause_state_mutex;
  bool pause_applied = false;
  std::atomic<bool> pause_game_running{false};
  std::shared_ptr<struct xe_texel_gpu_pause_hold> gpu_pause_hold;
};

static bool xe_texel_decode_launch_data(const std::string& hex,
                                        std::vector<uint8_t>* bytes) {
  if (!bytes || (hex.size() & 1)) return false;
  auto digit = [](char c) -> int {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
  };
  bytes->clear();
  bytes->reserve(hex.size() / 2);
  for (size_t i = 0; i < hex.size(); i += 2) {
    const int high = digit(hex[i]), low = digit(hex[i + 1]);
    if (high < 0 || low < 0) { bytes->clear(); return false; }
    bytes->push_back(static_cast<uint8_t>((high << 4) | low));
  }
  return true;
}

static void xe_texel_relaunch_worker_main(xe_texel_session* session) {
  while (session && session->emulator) {
    xe_texel_relaunch_request request;
    {
      std::unique_lock<std::mutex> lock(session->relaunch_mutex);
      session->relaunch_condition.wait(lock, [session]() {
        return session->relaunch_worker_stop.load(std::memory_order_acquire) ||
               session->queued_relaunch.has_value();
      });
      if (session->relaunch_worker_stop.load(std::memory_order_acquire)) {
        session->queued_relaunch.reset();
        session->relaunch_pending.store(false, std::memory_order_release);
        break;
      }
      request = std::move(*session->queued_relaunch);
      session->queued_relaunch.reset();
    }

    // Do not tear down the emulator from inside XamLoaderLaunchTitle. Wait
    // until ExitToDashboard has returned and HandOffToHostUI has suspended
    // the requesting guest thread.
    while (!session->relaunch_worker_stop.load(std::memory_order_acquire) &&
           !session->relaunch_handoff_accepted.load(std::memory_order_acquire)) {
      std::unique_lock<std::mutex> lock(session->relaunch_mutex);
      session->relaunch_condition.wait_for(lock, std::chrono::milliseconds(5));
    }
    if (session->relaunch_worker_stop.load(std::memory_order_acquire)) break;

    const uint32_t handoff_thread_id =
        session->relaunch_handoff_thread_id.load(std::memory_order_acquire);
    bool guest_thread_parked = false;
    while (!session->relaunch_worker_stop.load(std::memory_order_acquire)) {
      auto* kernel = session->emulator->kernel_state();
      if (!kernel) break;
      auto guest_thread = kernel->GetThreadByID(handoff_thread_id);
      // A missing thread means it already exited; otherwise wait for the
      // Suspend performed by HandOffToHostUI before RelaunchTitle terminates it.
      if (!guest_thread || guest_thread->suspend_count() != 0) {
        guest_thread_parked = true;
        break;
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    session->relaunch_handoff_accepted.store(false, std::memory_order_release);
    session->relaunch_handoff_thread_id.store(0, std::memory_order_release);
    if (!guest_thread_parked) break;

    std::vector<uint8_t> launch_data;
    if (!xe_texel_decode_launch_data(request.launch_data_hex, &launch_data)) {
      TexelIOSWindowDiagnosticCString("xenios_title_relaunch_invalid_launch_data",
          "XamLoaderLaunchTitle supplied malformed hexadecimal launch data");
      session->relaunch_pending.store(false, std::memory_order_release);
      continue;
    }
    try {
      TexelIOSWindowDiagnosticCString("xenios_title_relaunch_worker_begin",
          "Guest handoff is parked; running RelaunchTitle on a dedicated host thread");
      session->emulator->RelaunchTitle(request.host_path, request.launch_module,
          request.launch_flags, std::move(launch_data), true, request.package_path);
      {
        std::lock_guard<std::mutex> lock(session->relaunch_mutex);
        if (!session->queued_relaunch.has_value())
          session->relaunch_pending.store(false, std::memory_order_release);
      }
      TexelIOSWindowDiagnosticCString("xenios_title_relaunch_worker_complete",
          "RelaunchTitle returned with the Xbox game mount preserved");
    } catch (...) {
      {
        std::lock_guard<std::mutex> lock(session->relaunch_mutex);
        if (!session->queued_relaunch.has_value())
          session->relaunch_pending.store(false, std::memory_order_release);
      }
      TexelIOSWindowDiagnosticCString("xenios_title_relaunch_worker_exception",
          "Exception while executing Emulator::RelaunchTitle");
    }
  }
  if (session) session->relaunch_worker_running.store(false, std::memory_order_release);
}

struct xe_texel_gpu_pause_hold {
  std::mutex mutex;
  std::condition_variable cv;
  bool reached = false;
  bool release = false;
  void Release() { std::lock_guard<std::mutex> lock(mutex); release = true; cv.notify_all(); }
};

static void xe_texel_reconcile_pause(xe_texel_session* session) {
  if (!session || !session->emulator) return;
  for (;;) {
    const bool want = session->pause_game_running.load(std::memory_order_acquire) &&
        session->pause_desired.load(std::memory_order_acquire) != 0;
    if (want == session->pause_applied) return;
    xe::Emulator* emulator = session->emulator.get();
    if (want) {
      auto* graphics = emulator->graphics_system();
      auto* processor = graphics ? graphics->command_processor() : nullptr;
      if (processor) {
        auto hold = std::make_shared<xe_texel_gpu_pause_hold>();
        session->gpu_pause_hold = hold;
        const bool metal = dynamic_cast<xe::gpu::metal::MetalCommandProcessor*>(processor) != nullptr;
        processor->CallInThread([hold, processor, metal]() {
          if (metal) static_cast<xe::gpu::metal::MetalCommandProcessor*>(processor)
                         ->AwaitAllQueueOperationsCompletion();
          std::unique_lock<std::mutex> lock(hold->mutex);
          hold->reached = true; hold->cv.notify_all();
          hold->cv.wait(lock, [&hold]() { return hold->release; });
        });
        std::unique_lock<std::mutex> lock(hold->mutex);
        if (!hold->cv.wait_for(lock, std::chrono::milliseconds(3000),
                               [&hold]() { return hold->reached; })) {
          TexelIOSWindowDiagnosticCString("xenios_pause_gpu_timeout",
              "GPU worker did not reach the pause point within 3000 ms");
        }
      }
      if (auto* audio = emulator->audio_system()) audio->Pause();
      if (emulator->kernel_state()) {
        if (auto* scheduler = emulator->kernel_state()->guest_scheduler()) {
          uint32_t pending = 0;
          if (!scheduler->PauseDispatch(std::chrono::milliseconds(1500), &pending))
            TexelIOSWindowDiagnosticCString("xenios_pause_scheduler_timeout",
                "Guest dispatch threads did not fully settle within 1500 ms");
        }
      }
      session->pause_applied = true;
      TexelIOSWindowDiagnosticCString("xenios_emulation_paused",
          "GPU, audio and guest dispatch were paused through the XeniOS session bridge");
    } else {
      if (auto* audio = emulator->audio_system()) audio->Resume();
      if (emulator->kernel_state()) {
        if (auto* scheduler = emulator->kernel_state()->guest_scheduler())
          scheduler->ResumeDispatch();
      }
      if (session->gpu_pause_hold) {
        session->gpu_pause_hold->Release();
        session->gpu_pause_hold.reset();
      }
      session->pause_applied = false;
      TexelIOSWindowDiagnosticCString("xenios_emulation_resumed",
          "GPU, audio and guest dispatch resumed through the XeniOS session bridge");
    }
  }
}

static void xe_texel_install_pause_bridge(xe_texel_session* session) {
  if (!session) return;
  if (!session->pause_queue)
    session->pause_queue = dispatch_queue_create("texel.xenios.emulation-pause",
                                                  DISPATCH_QUEUE_SERIAL);
  session->ios_context.set_emulation_pause_callback(
      [session](xe::ui::IOSWindowedAppContext::EmulationPauseReason reason, bool paused) {
        const uint32_t bit = static_cast<uint32_t>(reason);
        if (paused) session->pause_desired.fetch_or(bit, std::memory_order_acq_rel);
        else session->pause_desired.fetch_and(~bit, std::memory_order_acq_rel);
        if (session->pause_queue) dispatch_async(session->pause_queue, ^{
          xe_texel_reconcile_pause(session);
        });
      });
}

static void xe_texel_end_pause_bridge(xe_texel_session* session) {
  if (!session) return;
  session->ios_context.set_emulation_pause_callback({});
  session->pause_desired.store(0, std::memory_order_release);
  session->pause_game_running.store(false, std::memory_order_release);
  if (session->pause_queue) {
    dispatch_sync(session->pause_queue, ^{ xe_texel_reconcile_pause(session); });
    dispatch_release(session->pause_queue);
    session->pause_queue = nullptr;
  }
}

static void xe_texel_title_worker_main(xe_texel_session* session) {
  if (!session || !session->emulator) return;
  xe::threading::set_name("Texel XeniOS Title");
  uint32_t observed_generation =
      session->title_launch_generation.load(std::memory_order_acquire);

  // Follow the current title's main thread. Xbox Original may replace the
  // initial xbox.xex with a XeFu title in-process; that handoff is not a game
  // exit, so wait for the relaunch worker and then follow the new main thread.
  for (;;) {
    if (!session->emulator || !session->emulator->kernel_state()) break;
    const uint32_t main_thread_id = session->emulator->main_thread_id();
    if (!main_thread_id) {
      if (session->title_stop_requested.load(std::memory_order_acquire)) break;
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
      continue;
    }

    auto* kernel = session->emulator->kernel_state();
    auto main_thread = kernel ? kernel->GetThreadByID(main_thread_id) : nullptr;
    if (!main_thread) {
      if (session->title_stop_requested.load(std::memory_order_acquire)) break;
      std::this_thread::sleep_for(std::chrono::milliseconds(10));
      continue;
    }

    bool main_thread_finished = false;
    while (!session->title_stop_requested.load(std::memory_order_acquire)) {
      const auto wait_result = xe::threading::Wait(
          main_thread->wait_handle(), false, std::chrono::milliseconds(50));
      if (wait_result == xe::threading::WaitResult::kSuccess ||
          wait_result == xe::threading::WaitResult::kFailed) {
        main_thread_finished = true;
        break;
      }
    }
    main_thread.reset();

    if (session->relaunch_pending.load(std::memory_order_acquire)) {
      while (session->relaunch_pending.load(std::memory_order_acquire) &&
             !session->relaunch_worker_stop.load(std::memory_order_acquire)) {
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
      }
      observed_generation =
          session->title_launch_generation.load(std::memory_order_acquire);
      if (!session->relaunch_worker_stop.load(std::memory_order_acquire) &&
          !session->title_stop_requested.load(std::memory_order_acquire)) {
        continue;
      }
    }

    const uint32_t current_generation =
        session->title_launch_generation.load(std::memory_order_acquire);
    if (main_thread_finished && current_generation != observed_generation &&
        !session->title_stop_requested.load(std::memory_order_acquire)) {
      observed_generation = current_generation;
      continue;
    }
    if (!session->title_stop_requested.load(std::memory_order_acquire) &&
        main_thread_finished &&
        main_thread_id != session->emulator->main_thread_id()) {
      continue;
    }
    break;
  }

  if (session->relaunch_pending.load(std::memory_order_acquire)) {
    while (session->relaunch_pending.load(std::memory_order_acquire) &&
           !session->relaunch_worker_stop.load(std::memory_order_acquire)) {
      std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
  }

  TexelIOSWindowDiagnosticCString("xenios_title_stop_begin",
      "Title worker owns the orderly game-stop and reset sequence");

  // A settings sheet or user pause may have held GPU/audio/guest dispatch.
  // Release every pause reason before ResetTitle joins those workers.
  session->pause_desired.store(0, std::memory_order_release);
  if (session->pause_queue) {
    dispatch_sync(session->pause_queue, ^{
      xe_texel_reconcile_pause(session);
    });
  }
  if (session->emulator && session->emulator->input_system()) {
    session->emulator->input_system()->ResetKeystrokes();
  }

  bool reset_ok = false;
  try {
    if (session->emulator && session->emulator->kernel_state()) {
      // Mirrors XeniOS' EmulatorThread teardown: ResetTitle stops the GPU,
      // scheduler and guest threads in order, then leaves the emulator ready
      // for a future launch. It also detaches the presenter via on_before_shutdown.
      session->emulator->ResetTitle();
      reset_ok = true;
    }
  } catch (...) {
    TexelIOSWindowDiagnosticCString("xenios_title_reset_exception",
        "Exception while XeniOS ResetTitle was stopping the game");
  }

  session->pause_game_running.store(false, std::memory_order_release);
  session->title_worker_running.store(false, std::memory_order_release);
  session->title_stop_requested.store(false, std::memory_order_release);
  TexelIOSWindowDiagnosticCString(
      reset_ok ? "xenios_title_stop_complete" : "xenios_title_stop_incomplete",
      reset_ok ? "XeniOS ResetTitle completed; returning to the Texel library"
               : "XeniOS title reset did not complete successfully");

  if (reset_ok && !session->detach_requested.load(std::memory_order_acquire)) {
    session->ios_context.NotifyGameExited();
  }
}

static bool xe_texel_start_title_worker(xe_texel_session* session) {
  if (!session || !session->emulator || session->title_worker_running.load()) return false;
  if (session->title_worker.joinable()) session->title_worker.join();
  session->title_stop_requested.store(false, std::memory_order_release);
  session->title_worker_running.store(true, std::memory_order_release);
  try {
    session->title_worker = std::thread(xe_texel_title_worker_main, session);
    TexelIOSWindowDiagnosticCString("xenios_title_worker_started",
        "Started the host title monitor and safe-stop worker");
    return true;
  } catch (...) {
    session->title_worker_running.store(false, std::memory_order_release);
    TexelIOSWindowDiagnosticCString("xenios_title_worker_start_failed",
        "Could not create the host title monitor thread");
    return false;
  }
}

static bool xe_texel_install_relaunch_callbacks(xe_texel_session* session) {
  if (!session || !session->emulator || !session->display_window) return false;
  session->emulator->set_on_launch_new_title(
      [session](const std::string& host_path, const std::string& launch_module,
                uint32_t launch_flags, const std::string& launch_data_hex,
                const std::string& xbox_disc, const std::string& package_path) {
        if (session->detach_requested.load(std::memory_order_acquire) ||
            session->relaunch_worker_stop.load(std::memory_order_acquire)) return;
        std::vector<uint8_t> validated_launch_data;
        if (!xe_texel_decode_launch_data(launch_data_hex, &validated_launch_data)) {
          TexelIOSWindowDiagnosticCString("xenios_title_relaunch_invalid_launch_data",
              "Rejected malformed hexadecimal launch data before parking the guest thread");
          return;
        }
        {
          std::lock_guard<std::mutex> lock(session->relaunch_mutex);
          if (session->relaunch_worker_stop.load(std::memory_order_acquire)) return;
          session->queued_relaunch = xe_texel_relaunch_request{
              host_path, launch_module, launch_flags, launch_data_hex, xbox_disc, package_path};
          session->relaunch_pending.store(true, std::memory_order_release);
        }
        TexelIOSWindowDiagnosticCString("xenios_title_relaunch_queued",
            xbox_disc.empty() ? "Queued XeFu relaunch; preserving current Xbox game mount"
                              : "Queued XeFu relaunch with an existing Xbox game mount");
        session->relaunch_condition.notify_one();
      });
  session->emulator->set_on_exit_to_dashboard([session]() {
    if (!session->relaunch_pending.load(std::memory_order_acquire) ||
        session->detach_requested.load(std::memory_order_acquire)) {
      TexelIOSWindowDiagnosticCString("xenios_title_relaunch_handoff_not_pending",
          "No host relaunch is pending; use normal title termination");
      return false;
    }
    auto* current_thread = xe::kernel::XThread::GetCurrentThread();
    if (!current_thread) {
      TexelIOSWindowDiagnosticCString("xenios_title_relaunch_handoff_no_guest_thread",
          "Dashboard callback had no current XThread to park");
      return false;
    }
    const uint32_t guest_thread_id = current_thread->thread_id();
    if (!guest_thread_id) {
      TexelIOSWindowDiagnosticCString("xenios_title_relaunch_handoff_invalid_thread_id",
          "Current XThread returned an invalid zero thread ID");
      return false;
    }
    session->relaunch_handoff_thread_id.store(guest_thread_id,
                                               std::memory_order_release);
    session->relaunch_handoff_accepted.store(true, std::memory_order_release);
    session->relaunch_condition.notify_one();
    TexelIOSWindowDiagnosticCString("xenios_title_relaunch_handoff_accepted",
        "Host worker will wait until HandOffToHostUI suspends the guest thread");
    return true;
  });
  session->emulator->on_before_shutdown.AddListener([session]() {
    const bool detached = session->ios_context.CallInUIThreadSynchronous([session]() {
      if (session->display_window) session->display_window->SetPresenter(nullptr);
    });
    TexelIOSWindowDiagnosticCString(
        detached ? "xenios_relaunch_presenter_detached"
                 : "xenios_relaunch_presenter_detach_failed",
        detached ? "Detached old presenter on UIKit thread before teardown"
                 : "Could not synchronously detach old presenter");
  });
  session->emulator->on_launch.AddListener(
      [session](uint32_t title_id, const std::string_view title_name) {
    session->title_launch_generation.fetch_add(1, std::memory_order_acq_rel);
    if (session->detach_requested.load(std::memory_order_acquire)) return;
    if (session->touch_host) {
      const std::string display_name = title_name.empty() ? "Xbox" : std::string(title_name);
      xe_texel_touch_host_set_game_title(
          session->touch_host, display_name.c_str(), title_id);
    }
    auto* graphics = session->emulator->graphics_system();
    auto* presenter = graphics ? graphics->presenter() : nullptr;
    if (!presenter) {
      TexelIOSWindowDiagnosticCString("xenios_relaunch_presenter_missing",
          "New title launched without a graphics presenter");
      return;
    }
    const bool attached = session->ios_context.CallInUIThreadSynchronous([session, presenter]() {
      if (!session->detach_requested.load(std::memory_order_acquire) &&
          session->display_window) session->display_window->SetPresenter(presenter);
    });
    if (attached) {
      TexelIOSWindowDiagnosticCString("xenios_relaunch_presenter_attached",
          "Attached new Metal presenter to Texel display window");
    } else {
      TexelIOSWindowDiagnosticCString("xenios_relaunch_presenter_attach_failed",
          "Could not attach new presenter on UIKit thread");
    }
  });
  session->emulator->on_relaunch_failed.AddListener([session]() {
    {
      std::lock_guard<std::mutex> lock(session->relaunch_mutex);
      if (!session->queued_relaunch.has_value())
        session->relaunch_pending.store(false, std::memory_order_release);
    }
    TexelIOSWindowDiagnosticCString("xenios_title_relaunch_failed",
        "XeniOS reported that the in-process title relaunch failed");
  });
  try {
    session->relaunch_worker_running.store(true, std::memory_order_release);
    session->relaunch_worker = std::thread(xe_texel_relaunch_worker_main, session);
  } catch (...) {
    session->relaunch_worker_running.store(false, std::memory_order_release);
    session->emulator->set_on_launch_new_title({});
    session->emulator->set_on_exit_to_dashboard({});
    TexelIOSWindowDiagnosticCString("xenios_title_relaunch_worker_start_failed",
        "Could not create dedicated title relaunch worker");
    return false;
  }
  TexelIOSWindowDiagnosticCString("xenios_title_relaunch_callbacks_ready",
      "Installed Xam title relaunch and dashboard handoff callbacks");
  return true;
}

static void xe_texel_stop_relaunch_worker(xe_texel_session* session) {
  if (!session) return;
  session->detach_requested.store(true, std::memory_order_release);
  session->title_stop_requested.store(true, std::memory_order_release);
  session->relaunch_worker_stop.store(true, std::memory_order_release);
  {
    std::lock_guard<std::mutex> lock(session->relaunch_mutex);
    session->queued_relaunch.reset();
    session->relaunch_pending.store(false, std::memory_order_release);
  }
  session->relaunch_condition.notify_all();
  while (session->relaunch_worker_running.load(std::memory_order_acquire)) {
    if (session->ios_context.IsInUIThread())
      session->ios_context.ExecutePendingFunctionsFromUIThread();
    std::this_thread::sleep_for(std::chrono::milliseconds(1));
  }
  if (session->relaunch_worker.joinable()) session->relaunch_worker.join();
  if (session->emulator) {
    session->emulator->set_on_launch_new_title({});
    session->emulator->set_on_exit_to_dashboard({});
  }
}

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

extern "C" uint32_t xe_texel_abi_version(void) { return 5; }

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
    // The native XeniOS launcher forwards UIKit layout changes to iOSWindow.
    // Texel hosts its own UIViewController, so wire the same callback here.
    session->ios_context.set_layout_changed_callback([session]() {
      if (session->display_window) {
        static_cast<xe::ui::iOSWindow*>(session->display_window.get())->HandleSizeChange();
      }
    });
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

extern "C" xe_texel_result xe_texel_session_notify_layout_changed(
    xe_texel_session* session) {
  if (!session || !session->display_window) {
    return XE_TEXEL_INVALID_STATE;
  }
  session->ios_context.NotifyLayoutChanged();
  return XE_TEXEL_OK;
}

extern "C" xe_texel_result xe_texel_session_show_xbox_menu(
    xe_texel_session* session) {
  if (!session || !session->touch_host ||
      !session->pause_game_running.load(std::memory_order_acquire)) {
    return XE_TEXEL_INVALID_STATE;
  }
  return xe_texel_touch_host_show_xbox_menu(session->touch_host)
             ? XE_TEXEL_OK : XE_TEXEL_HOST_VIEW_FAILED;
}

extern "C" xe_texel_result xe_texel_session_hide_xbox_menu(
    xe_texel_session* session) {
  if (!session || !session->touch_host) return XE_TEXEL_INVALID_STATE;
  return xe_texel_touch_host_hide_xbox_menu(session->touch_host)
             ? XE_TEXEL_OK : XE_TEXEL_HOST_VIEW_FAILED;
}

extern "C" xe_texel_result xe_texel_session_set_user_paused(
    xe_texel_session* session, uint8_t paused) {
  if (!session || !session->initialized ||
      !session->pause_game_running.load(std::memory_order_acquire)) {
    return XE_TEXEL_INVALID_STATE;
  }
  session->ios_context.SetEmulationPaused(
      xe::ui::IOSWindowedAppContext::EmulationPauseReason::kUser, paused != 0);
  return XE_TEXEL_OK;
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
      char setup_detail[192];
      std::snprintf(setup_detail, sizeof(setup_detail),
                    "Emulator::Setup status=0x%08X use_interpreter=%u",
                    static_cast<unsigned int>(setup_status),
                    static_cast<unsigned int>(use_interpreter));
      TexelIOSWindowDiagnosticCString("xenios_emulator_setup_failed",
                                       setup_detail);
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

    if (!xe_texel_install_relaunch_callbacks(session)) {
      TexelIOSWindowDiagnosticCString(
          "xenios_title_relaunch_callbacks_install_failed",
          "Could not install callbacks required for Xbox Original XeFu handoff");
      session->emulator->Shutdown();
      return XE_TEXEL_SUBSYSTEM_INIT_FAILED;
    }
    session->initialized = true;
    xe_texel_install_pause_bridge(session);

    session->ios_context.set_guest_display_refresh_cap_getter(
        []() { return IsGuestDisplayRefreshCapped(); });
    session->ios_context.set_guest_display_refresh_cap_setter(
        [](bool capped) { SetGuestDisplayRefreshCap(capped); });
    session->ios_context.set_frame_rate_limit_callbacks(
        []() { return uint32_t(cvars::framerate_limit); },
        [](uint32_t limit) { SetFramerateLimit(limit); });
    session->ios_context.set_present_letterbox_getter(
        []() { return cvars::present_letterbox; });
    session->ios_context.set_present_letterbox_setter(
        [](bool enabled) {
          xe_texel_set_game_cvar<bool>("present_letterbox", enabled);
        });
    session->ios_context.set_picture_callbacks(
        [session]() {
          xe::ui::IOSWindowedAppContext::Picture picture;
          auto* patcher = session->emulator ? session->emulator->patcher() : nullptr;
          if (!patcher) return picture;
          const auto state = patcher->Picture();
          if (!state.setting) return picture;
          picture.available = true;
          picture.levels = state.setting->levels;
          picture.edram = state.setting->edram;
          picture.metalfx = state.setting->metalfx;
          std::copy_n(state.setting->pixels, 3, picture.pixels);
          picture.live = state.live;
          picture.extended_edram = state.extended_edram;
          picture.alternative = state.alternative;
          picture.level = int(state.level);
          picture.automatic = int(state.automatic);
          picture.memory_max = int(state.memory_max);
          picture.why = int(state.why);
          picture.chosen_auto = cvars::screen_fill_detail == "auto";
          if (session->emulator->graphics_system()) {
            std::tie(picture.width, picture.height) =
                session->emulator->graphics_system()->GetSwapSize();
            picture.frames_per_second =
                session->emulator->graphics_system()->GetFramesPerSecond();
          }
          return picture;
        },
        [session](const std::string& quality) {
          xe_texel_set_game_cvar<std::string>("screen_fill_detail", quality);
          if (session->emulator && session->emulator->patcher()) {
            session->emulator->patcher()->UpdatePictureSize();
          }
        });
    session->ios_context.set_screen_fill_available_callback([session]() {
      return session->emulator && session->emulator->patcher() &&
             session->emulator->patcher()->HasFillPatches();
    });
    session->ios_context.set_large_guest_frame_callback([session]() {
      return session->emulator && session->emulator->patcher() &&
             session->emulator->patcher()->UsesExtendedEdram();
    });

    session->ios_context.set_achievements_snapshot_callback(
        [session](uint32_t user_index, uint32_t title_id) {
          xe::ui::IOSAchievementsSnapshot snapshot;
          auto* kernel = session->emulator ? session->emulator->kernel_state() : nullptr;
          auto* xam_state = kernel ? kernel->xam_state() : nullptr;
          if (!xam_state || !xam_state->achievement_manager()) return snapshot;
          auto* profile = xam_state->GetUserProfile(user_index);
          if (!profile) return snapshot;

          uint32_t resolved_title_id = title_id;
          if (!resolved_title_id && xam_state->spa_info()) {
            resolved_title_id = xam_state->spa_info()->title_id();
          }
          if (!resolved_title_id) return snapshot;

          snapshot.title_id = resolved_title_id;
          auto title_info =
              xam_state->user_tracker()->GetUserTitleInfo(profile->xuid(), resolved_title_id);
          if (title_info) {
            snapshot.title_name = xe::to_utf8(title_info->title_name);
            snapshot.achievements_total = title_info->achievements_count;
            snapshot.achievements_unlocked = title_info->unlocked_achievements_count;
            snapshot.gamerscore_total = title_info->gamerscore_amount;
            snapshot.gamerscore_earned = title_info->title_earned_gamerscore;
          }

          const auto achievements = xam_state->achievement_manager()->GetTitleAchievements(
              profile->xuid(), resolved_title_id);
          snapshot.achievements.reserve(achievements.size());
          uint32_t computed_unlocked = 0;
          uint32_t computed_total_score = 0;
          uint32_t computed_earned_score = 0;
          for (const auto& achievement : achievements) {
            xe::ui::IOSAchievementEntry entry;
            entry.achievement_id = achievement.achievement_id;
            entry.gamerscore = achievement.gamerscore;
            entry.flags = achievement.flags;
            entry.unlocked = achievement.IsUnlocked();
            entry.unlocked_online = achievement.IsUnlockedOnline();
            entry.show_unachieved =
                (achievement.flags & static_cast<uint32_t>(
                    xe::kernel::xam::AchievementFlags::kShowUnachieved)) != 0;
            entry.title = xe::to_utf8(achievement.achievement_name);
            entry.unlocked_description = xe::to_utf8(achievement.unlocked_description);
            entry.locked_description = xe::to_utf8(achievement.locked_description);
            const auto icon = xam_state->achievement_manager()->GetAchievementIcon(
                profile->xuid(), resolved_title_id, achievement.achievement_id);
            entry.icon_data.assign(icon.begin(), icon.end());
            computed_total_score += achievement.gamerscore;
            if (entry.unlocked) {
              ++computed_unlocked;
              computed_earned_score += achievement.gamerscore;
            }
            snapshot.achievements.push_back(std::move(entry));
          }
          if (!snapshot.achievements_total) {
            snapshot.achievements_total = static_cast<uint32_t>(snapshot.achievements.size());
          }
          if (!snapshot.achievements_unlocked) snapshot.achievements_unlocked = computed_unlocked;
          if (!snapshot.gamerscore_total) snapshot.gamerscore_total = computed_total_score;
          if (!snapshot.gamerscore_earned) snapshot.gamerscore_earned = computed_earned_score;
          return snapshot;
        });

    session->ios_context.set_game_terminate_callback([session]() {
      if (!session->title_worker_running.load(std::memory_order_acquire)) return false;
      session->title_stop_requested.store(true, std::memory_order_release);
      TexelIOSWindowDiagnosticCString("xenios_title_stop_requested",
          "Native XeniOS menu requested a safe title stop");
      return true;
    });
    session->ios_context.set_game_exited_callback([session]() {
      const bool detaching = session->detach_requested.load(std::memory_order_acquire);
      TexelIOSWindowDiagnosticCString(
          "xenios_game_exited_callback", detaching ? "Callback suppressed: session detaching"
                                                   : "Callback accepted; dispatching library return");
      if (detaching) return;
      dispatch_async(dispatch_get_main_queue(), ^{
        TexelIOSWindowDiagnosticCString(
            "xenios_exit_to_library_dispatch", "Posting Texel library return notification");
        xe_texel_touch_host_notify_exit_to_library();
      });
    });
    session->ios_context.set_live_settings_apply_callback(
        [session](const std::function<void()>& apply) {
          if (!apply) return;
          if (!session->pause_game_running.load(std::memory_order_acquire) ||
              !session->pause_queue) {
            apply();
            return;
          }
          session->ios_context.SetEmulationPaused(
              xe::ui::IOSWindowedAppContext::EmulationPauseReason::kShaderPreparation, true);
          dispatch_sync(session->pause_queue, ^{
            xe_texel_reconcile_pause(session);
          });
          apply();
          session->ios_context.SetEmulationPaused(
              xe::ui::IOSWindowedAppContext::EmulationPauseReason::kShaderPreparation, false);
          dispatch_sync(session->pause_queue, ^{
            xe_texel_reconcile_pause(session);
          });
        });
    session->ios_context.set_emulation_pause_settled_callback(
        [session](std::function<void()> done) {
          if (!done) return;
          if (!session->pause_queue) {
            dispatch_async(dispatch_get_main_queue(), ^{ done(); });
            return;
          }
          dispatch_async(session->pause_queue, ^{
            xe_texel_reconcile_pause(session);
            dispatch_async(dispatch_get_main_queue(), ^{ done(); });
          });
        });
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
  return xe_texel_session_launch_path_for_platform(
      session, game_path, XE_TEXEL_PLATFORM_AUTO);
}

extern "C" xe_texel_result xe_texel_session_launch_path_for_platform(
    xe_texel_session* session, const char* game_path, uint8_t platform) {
  if (!session || !game_path || !game_path[0] ||
      platform > XE_TEXEL_PLATFORM_XBOX_360) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  if (!session->initialized || !session->emulator) {
    return XE_TEXEL_INVALID_STATE;
  }
  try {
    session->pause_game_running.store(true, std::memory_order_release);
    const auto hint = static_cast<xe::Emulator::LaunchPlatformHint>(platform);
    const char* platform_name =
        platform == XE_TEXEL_PLATFORM_XBOX_ORIGINAL ? "xbox_original" :
        platform == XE_TEXEL_PLATFORM_XBOX_360 ? "xbox_360" : "auto";
    TexelIOSWindowDiagnosticCString(
        "xenios_launch_platform_hint", platform_name);
    TexelIOSWindowDiagnosticCString("xenios_launch_path_begin",
                                     "Emulator::LaunchPath entered");
    const xe::X_STATUS status = session->emulator->LaunchPath(game_path, {}, hint);
    TexelIOSWindowDiagnosticCString(
        XSUCCEEDED(status) ? "xenios_launch_path_accepted"
                           : "xenios_launch_path_failed",
        ("LaunchPath status=" + std::to_string(static_cast<int>(status))).c_str());
    if (XFAILED(status)) {
      session->pause_game_running.store(false, std::memory_order_release);
    } else {
      const std::string title = std::filesystem::path(game_path).stem().string();
      xe_texel_touch_host_set_game_title(
          session->touch_host, title.c_str(), session->emulator->title_id());
      if (!xe_texel_start_title_worker(session)) {
        TexelIOSWindowDiagnosticCString("xenios_title_worker_start_failed",
            "The game launched but its orderly stop monitor could not be started");
      }
    }
    return XSUCCEEDED(status) ? XE_TEXEL_OK : XE_TEXEL_LAUNCH_FAILED;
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
  xe_texel_stop_relaunch_worker(session);
  if (session->title_worker.joinable() &&
      session->title_worker.get_id() != std::this_thread::get_id()) {
    const bool wait_on_ui_thread = session->ios_context.IsInUIThread();
    if (session->title_worker_running.load(std::memory_order_acquire)) {
      TexelIOSWindowDiagnosticCString(
          "xenios_title_worker_wait_begin",
          wait_on_ui_thread
              ? "Waiting for title worker while servicing queued UIKit callbacks"
              : "Waiting for title worker from a non-UI thread");
    }
    while (session->title_worker_running.load(std::memory_order_acquire)) {
      // ResetTitle may synchronously request presenter teardown on the UI
      // thread. Keep servicing XeniOS' UI queue while waiting, just as the
      // relaunch-worker shutdown path already does, so the worker cannot wait
      // on a UI thread that is blocked in join().
      if (session->ios_context.IsInUIThread()) {
        session->ios_context.ExecutePendingFunctionsFromUIThread();
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    session->title_worker.join();
    TexelIOSWindowDiagnosticCString(
        "xenios_title_worker_wait_complete",
        "Title worker exited and its thread was joined");
  }
  session->ios_context.set_game_terminate_callback({});
  session->ios_context.set_game_exited_callback({});
  session->ios_context.set_live_settings_apply_callback({});
  session->ios_context.set_emulation_pause_settled_callback({});
  xe_texel_end_pause_bridge(session);
  if (session->display_window) {
    session->ios_context.CallInUIThreadSynchronous([session]() {
      if (session->display_window) session->display_window->SetPresenter(nullptr);
    });
  }
  if (session->emulator && session->initialized) {
    session->emulator->Shutdown();
    session->initialized = false;
  }
  xe_texel_result detach_result = XE_TEXEL_OK;
  if (session->display_window) {
    try {
      if (session->display_window->phase() == xe::ui::Window::Phase::kOpen) {
        session->display_window->RequestClose();
      }
    } catch (...) {
      // Do not return here: touch-host and UIKit references must still be detached.
      detach_result = XE_TEXEL_HOST_VIEW_FAILED;
      TexelIOSWindowDiagnosticCString(
          "xenios_window_request_close_failed",
          "Window close raised an exception; continuing remaining detach cleanup");
    }
    try {
      session->display_window.reset();
    } catch (...) {
      detach_result = XE_TEXEL_HOST_VIEW_FAILED;
      TexelIOSWindowDiagnosticCString(
          "xenios_window_release_failed",
          "Window release raised an exception during detach");
    }
  }
  if (session->touch_host) {
    xe_texel_touch_host_detach(session->touch_host, &session->ios_context);
    session->touch_host = nullptr;
  }
  session->ios_context.set_metal_view(nullptr);
  session->ios_context.set_view_controller(nullptr);
  TexelIOSWindowDiagnosticCString(
      detach_result == XE_TEXEL_OK ? "xenios_view_detach_complete" : "xenios_view_detach_completed_with_error",
      detach_result == XE_TEXEL_OK ? "Native view detach completed" : "Native view detach cleanup completed with a window error");
  return detach_result;
}


namespace {

void xe_texel_copy_zar_error(char* destination, size_t capacity,
                             const std::string& message) {
  if (!destination || !capacity) {
    return;
  }
  const size_t copied = std::min(capacity - 1, message.size());
  if (copied) {
    std::memcpy(destination, message.data(), copied);
  }
  destination[copied] = '\0';
}

}  // namespace

extern "C" xe_texel_result xe_texel_zar_estimate_path(
    const char* source_path, const char* output_path,
    uint64_t* out_input_bytes, uint64_t* out_estimated_output_bytes,
    char* error_message, uint64_t error_message_capacity) {
  if (!source_path || !source_path[0] || !output_path || !output_path[0] ||
      !out_input_bytes || !out_estimated_output_bytes ||
      (error_message_capacity && !error_message)) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  *out_input_bytes = 0;
  *out_estimated_output_bytes = 0;
  xe_texel_copy_zar_error(error_message, static_cast<size_t>(error_message_capacity), "");
  try {
    const xe::vfs::ZarConversionEstimate estimate =
        xe::vfs::EstimatePathToZar(source_path, output_path);
    *out_input_bytes = estimate.input_bytes;
    *out_estimated_output_bytes = estimate.estimated_output_bytes;
    xe_texel_copy_zar_error(error_message, static_cast<size_t>(error_message_capacity),
                            estimate.error_message);
    return estimate.success ? XE_TEXEL_OK : XE_TEXEL_OPERATION_FAILED;
  } catch (...) {
    xe_texel_copy_zar_error(
        error_message, static_cast<size_t>(error_message_capacity),
        "Unexpected exception while estimating ZAR output.");
    return XE_TEXEL_OPERATION_FAILED;
  }
}

extern "C" xe_texel_result xe_texel_zar_convert_path(
    const char* source_path, const char* output_path,
    xe_texel_zar_progress_callback progress_callback,
    xe_texel_zar_cancel_callback cancel_callback, void* callback_context,
    uint32_t* out_files_written, uint64_t* out_bytes_written,
    uint64_t* out_total_bytes, uint8_t* out_storage_full,
    char* error_message, uint64_t error_message_capacity) {
  if (!source_path || !source_path[0] || !output_path || !output_path[0] ||
      !out_files_written || !out_bytes_written || !out_total_bytes ||
      !out_storage_full || (error_message_capacity && !error_message)) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  *out_files_written = 0;
  *out_bytes_written = 0;
  *out_total_bytes = 0;
  *out_storage_full = 0;
  xe_texel_copy_zar_error(error_message, static_cast<size_t>(error_message_capacity), "");
  try {
    xe::vfs::ZarConversionProgressCallback progress;
    if (progress_callback) {
      progress = [progress_callback, callback_context](
                     const xe::vfs::ZarConversionProgress& update) {
        progress_callback(update.bytes_written, update.total_bytes,
                          update.files_written, update.current_path.c_str(),
                          update.finalizing ? 1 : 0, callback_context);
      };
    }
    xe::vfs::ZarConversionCancelCallback cancel;
    if (cancel_callback) {
      cancel = [cancel_callback, callback_context]() {
        return cancel_callback(callback_context) != 0;
      };
    }

    const xe::vfs::ZarConversionResult conversion =
        xe::vfs::ConvertPathToZar(source_path, output_path, std::move(progress),
                                  std::move(cancel));
    *out_files_written = conversion.files_written;
    *out_bytes_written = conversion.bytes_written;
    *out_total_bytes = conversion.total_bytes;
    *out_storage_full = conversion.storage_full ? 1 : 0;
    xe_texel_copy_zar_error(error_message, static_cast<size_t>(error_message_capacity),
                            conversion.error_message);
    if (conversion.success) {
      return XE_TEXEL_OK;
    }
    return conversion.cancelled ? XE_TEXEL_CANCELLED
                                : XE_TEXEL_OPERATION_FAILED;
  } catch (...) {
    xe_texel_copy_zar_error(
        error_message, static_cast<size_t>(error_message_capacity),
        "Unexpected exception while converting to ZAR.");
    return XE_TEXEL_OPERATION_FAILED;
  }
}

extern "C" xe_texel_result xe_texel_zar_validate_archive(
    const char* archive_path, uint8_t* out_valid, char* error_message,
    uint64_t error_message_capacity) {
  if (!archive_path || !archive_path[0] || !out_valid ||
      (error_message_capacity && !error_message)) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  *out_valid = 0;
  xe_texel_copy_zar_error(error_message, static_cast<size_t>(error_message_capacity), "");
  try {
    std::string validation_error;
    const bool valid =
        xe::vfs::ValidateZarArchive(archive_path, &validation_error);
    *out_valid = valid ? 1 : 0;
    xe_texel_copy_zar_error(error_message, static_cast<size_t>(error_message_capacity),
                            validation_error);
    return valid ? XE_TEXEL_OK : XE_TEXEL_OPERATION_FAILED;
  } catch (...) {
    xe_texel_copy_zar_error(
        error_message, static_cast<size_t>(error_message_capacity),
        "Unexpected exception while validating the ZAR archive.");
    return XE_TEXEL_OPERATION_FAILED;
  }
}

extern "C" xe_texel_result xe_texel_xefu_set_storage_root(
    const char* storage_path) {
  if (!storage_path || !storage_path[0]) {
    return XE_TEXEL_INVALID_ARGUMENT;
  }
  try {
    const std::filesystem::path root(storage_path);
    std::filesystem::create_directories(root);
    cvars::storage_root = root;
    return XE_TEXEL_OK;
  } catch (...) {
    return XE_TEXEL_OPERATION_FAILED;
  }
}

extern "C" uint8_t xe_texel_xefu_is_ready(void) {
  try {
    return xe::ui::IsIOSXeFuReady() ? 1 : 0;
  } catch (...) {
    return 0;
  }
}

extern "C" xe_texel_result xe_texel_session_destroy_checked(
    xe_texel_session* session) {
  if (!session) {
    return XE_TEXEL_OK;
  }
  const xe_texel_result detach_result =
      xe_texel_session_detach_ios_view(session);
  if (detach_result != XE_TEXEL_OK) {
    TexelIOSWindowDiagnosticCString(
        "xenios_session_destroy_refused",
        "Native session retained because view detachment did not complete cleanly");
    return detach_result;
  }
  delete session;
  return XE_TEXEL_OK;
}

extern "C" void xe_texel_session_destroy(xe_texel_session* session) {
  (void)xe_texel_session_destroy_checked(session);
}

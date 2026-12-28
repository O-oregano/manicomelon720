#!/usr/bin/env python3
"""Trace original-Xbox XeFu dispatch, XEX loading, and first guest-thread execution."""
from pathlib import Path

ROOT = Path("xenios/src/xenia")


def replace_once(path: Path, old: str, new: str, label: str) -> None:
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{label}: expected one anchor in {path}, found {count}")
    path.write_text(source.replace(old, new, 1))


def declare_logger(path: Path) -> None:
    source = path.read_text()
    declaration = 'extern "C" void TexelIOSWindowDiagnosticCString(const char*, const char*);\n\n'
    if declaration.strip() in source:
        return
    anchor = "namespace xe {"
    if source.count(anchor) < 1:
        raise SystemExit(f"Cannot find namespace anchor in {path}")
    source = source.replace(anchor, declaration + anchor, 1)
    path.write_text(source)


# The logger is implemented by the iOS window adapter and writes synchronously
# to the same Documents/XeniOS-video-diagnostics.log file exported by Texel.
for relative in (
    "cpu/xex_module.cc",
    "kernel/kernel_state.cc",
    "kernel/xthread.cc",
):
    declare_logger(ROOT / relative)

# 1. Trace the exact boundary between XeFu setup, launcher mounting, and XEX boot.
emulator = ROOT / "emulator.cc"
replace_once(
    emulator,
    '''  InsertXboxGame(path);
  X_STATUS result = MountPath(launcher, "\\\\Device\\\\Package_0");
  return result ? result : LaunchXexFile(launcher);''',
    '''  const std::string launch_detail =
      "xbe=" + std::string(xbe_name) +
      "; launched_by=" + std::to_string(launched_by) +
      "; launch_data_bytes=" + std::to_string(loader_data.launch_data.size()) +
      "; xefu_launcher=" + xe::strip_pii(xe::path_to_utf8(launcher));
  TexelIOSWindowDiagnosticCString("xenios_xefu_launch_data_ready",
                                  launch_detail.c_str());
  InsertXboxGame(path);
  TexelIOSWindowDiagnosticCString("xenios_xbox_game_inserted",
                                  "Original Xbox game inserted into virtual drive");
  X_STATUS result = MountPath(launcher, "\\\\Device\\\\Package_0");
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_launcher_mount_result",
      ("status=" + std::to_string(static_cast<int32_t>(result))).c_str());
  if (XFAILED(result)) {
    return result;
  }
  TexelIOSWindowDiagnosticCString("xenios_xefu_launcher_launch_begin",
                                  "Calling LaunchXexFile for selected XeFu launcher");
  result = LaunchXexFile(launcher);
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_launcher_launch_result",
      ("status=" + std::to_string(static_cast<int32_t>(result))).c_str());
  return result;''',
    "XeFu launch/mount boundary",
)

replace_once(
    emulator,
    '''  X_STATUS result = CompleteLaunch(path, fs_path);

  if (XFAILED(result)) {''',
    '''  TexelIOSWindowDiagnosticCString(
      "xenios_launch_xex_complete_launch_begin",
      ("path=" + xe::strip_pii(xe::path_to_utf8(path)) +
       "; guest_path=" + fs_path).c_str());
  X_STATUS result = CompleteLaunch(path, fs_path);
  TexelIOSWindowDiagnosticCString(
      "xenios_launch_xex_complete_launch_result",
      ("status=" + std::to_string(static_cast<int32_t>(result))).c_str());

  if (XFAILED(result)) {''',
    "LaunchXexFile CompleteLaunch boundary",
)

# 2. Trace XEX image decryption and the second-stage PE/import/memory load.
xex = ROOT / "cpu/xex_module.cc"
replace_once(
    xex,
    '''bool XexModule::Load(const std::string_view name, const std::string_view path,
                     const void* xex_addr, size_t xex_length) {
  auto src_header = reinterpret_cast<const xex2_header*>(xex_addr);''',
    '''bool XexModule::Load(const std::string_view name, const std::string_view path,
                     const void* xex_addr, size_t xex_length) {
  const std::string detail =
      "module=" + std::string(name) +
      "; path=" + std::string(path) +
      "; bytes=" + std::to_string(xex_length);
  TexelIOSWindowDiagnosticCString("xenios_xex_load_begin", detail.c_str());
  auto src_header = reinterpret_cast<const xex2_header*>(xex_addr);''',
    "XexModule::Load begin",
)
replace_once(
    xex,
    '''  // Note: caller will have to call LoadContinue once it's determined whether a
  // patch file exists or not!
  return true;
}''',
    '''  // Note: caller will have to call LoadContinue once it's determined whether a
  // patch file exists or not!
  TexelIOSWindowDiagnosticCString(
      "xenios_xex_image_loaded",
      ("module=" + name_ + "; base=" + std::to_string(base_address_) +
       "; image_bytes=" + std::to_string(image_size())).c_str());
  return true;
}''',
    "XexModule::Load success",
)
replace_once(
    xex,
    '''bool XexModule::LoadContinue() {
  // Second part of image load''',
    '''bool XexModule::LoadContinue() {
  TexelIOSWindowDiagnosticCString(
      "xenios_xex_load_continue_begin",
      ("module=" + name_ + "; path=" + path_).c_str());
  // Second part of image load''',
    "XexModule::LoadContinue begin",
)
replace_once(
    xex,
    '''  if (has_code() && ReadPEHeaders()) {
    XELOGE("Failed to load XEX PE headers!");
    return false;
  }''',
    '''  if (has_code() && ReadPEHeaders()) {
    TexelIOSWindowDiagnosticCString(
        "xenios_xex_pe_headers_failed",
        ("module=" + name_ + "; path=" + path_).c_str());
    XELOGE("Failed to load XEX PE headers!");
    return false;
  }''',
    "XEX PE header failure",
)
replace_once(
    xex,
    '''  return true;
}

void XexModule::Precompile() {''',
    '''  TexelIOSWindowDiagnosticCString(
      "xenios_xex_load_continue_complete",
      ("module=" + name_ + "; base=" + std::to_string(base_address_) +
       "; low=" + std::to_string(low_address_) +
       "; high=" + std::to_string(high_address_) +
       "; missing_imports=" + std::to_string(missing_import_libs_.size())).c_str());
  return true;
}

void XexModule::Precompile() {''',
    "XEX LoadContinue success",
)

# 3. Trace kernel module completion, patching, and precompile boundary.
kernel = ROOT / "kernel/kernel_state.cc"
replace_once(
    kernel,
    '''  XThread* loader = XThread::GetCurrentThread();
  X_RESULT result = module->LoadContinue();
  if (XFAILED(result)) {''',
    '''  XThread* loader = XThread::GetCurrentThread();
  const std::string module_detail =
      "path=" + module->path() +
      "; title_id=" + std::to_string(module->title_id()) +
      "; entry_point=" + std::to_string(module->entry_point()) +
      "; call_entry=" + (call_entry ? "true" : "false");
  TexelIOSWindowDiagnosticCString("xenios_kernel_module_finish_begin",
                                  module_detail.c_str());
  X_RESULT result = module->LoadContinue();
  if (XFAILED(result)) {
    TexelIOSWindowDiagnosticCString(
        "xenios_kernel_module_finish_failed",
        ("path=" + module->path() +
         "; status=" + std::to_string(static_cast<int32_t>(result))).c_str());''',
    "FinishLoadingUserModule begin/failure",
)
replace_once(
    kernel,
    '''  if (call_entry && loader) {
    AttachPendingModules(loader, loader->thread_id());
  }
  return result;
}

void KernelState::AttachPendingModules''',
    '''  if (call_entry && loader) {
    AttachPendingModules(loader, loader->thread_id());
  }
  TexelIOSWindowDiagnosticCString(
      "xenios_kernel_module_finish_complete",
      ("path=" + module->path() +
       "; entry_point=" + std::to_string(module->entry_point())).c_str());
  return result;
}

void KernelState::AttachPendingModules''',
    "FinishLoadingUserModule success",
)

# 4. Record the first guest entrypoints and their return/reentry behavior.
xthread = ROOT / "kernel/xthread.cc"
source = xthread.read_text()
if "#include <atomic>" not in source:
    source = source.replace(
        '#include "xenia/kernel/xthread.h"',
        '#include "xenia/kernel/xthread.h"\n\n#include <atomic>',
        1,
    )
xthread.write_text(source)
replace_once(
    xthread,
    '''void XThread::Execute() {
  XELOGD("XThread::Execute thid {} (handle={:08X}, '{}', native={:08X})",''',
    '''void XThread::Execute() {
  static std::atomic<uint32_t> texel_guest_thread_starts{0};
  const uint32_t texel_guest_thread_index =
      texel_guest_thread_starts.fetch_add(1, std::memory_order_relaxed);
  const bool texel_trace_guest_thread = texel_guest_thread_index < 20 || main_thread_;
  if (texel_trace_guest_thread) {
    const std::string detail =
        "thread_id=" + std::to_string(thread_id_) +
        "; main=" + (main_thread_ ? "true" : "false") +
        "; name=" + thread_name_ +
        "; start=" + std::to_string(creation_params_.start_address) +
        "; xapi_startup=" + std::to_string(creation_params_.xapi_thread_startup) +
        "; context=" + std::to_string(creation_params_.start_context);
    TexelIOSWindowDiagnosticCString("xenios_guest_thread_start", detail.c_str());
  }
  XELOGD("XThread::Execute thid {} (handle={:08X}, '{}', native={:08X})",''',
    "XThread::Execute entry",
)
replace_once(
    xthread,
    '''#if !XE_PLATFORM_WIN32
  try {
    exit_code = static_cast<int>(kernel_state()->processor()->Execute(
        thread_state_, address, args.data(), args.size()));
    next_address = 0;''',
    '''#if !XE_PLATFORM_WIN32
  try {
    exit_code = static_cast<int>(kernel_state()->processor()->Execute(
        thread_state_, address, args.data(), args.size()));
    if (texel_trace_guest_thread) {
      TexelIOSWindowDiagnosticCString(
          "xenios_guest_thread_execute_returned",
          ("thread_id=" + std::to_string(thread_id_) +
           "; address=" + std::to_string(address) +
           "; exit_code=" + std::to_string(exit_code)).c_str());
    }
    next_address = 0;''',
    "XThread initial Execute return",
)

# 5. Trace execution after guest entry, including reentry, raw execution, and exits.
replace_once(
    xthread,
    '''  uint32_t next_address;
#if !XE_PLATFORM_WIN32
  try {''',
    '''  uint32_t next_address;
  if (texel_trace_guest_thread) {
    TexelIOSWindowDiagnosticCString(
        "xenios_guest_execute_begin",
        ("thread_id=" + std::to_string(thread_id_) +
         "; address=" + std::to_string(address) +
         "; want_exit_code=" + (want_exit_code ? "true" : "false")).c_str());
  }
#if !XE_PLATFORM_WIN32
  try {''',
    "XThread guest execute begin",
)
replace_once(
    xthread,
    '''    try {
      kernel_state()->processor()->ExecuteRaw(thread_state_, next_address);
      next_address = 0;''',
    '''    try {
      if (texel_trace_guest_thread) {
        TexelIOSWindowDiagnosticCString(
            "xenios_guest_execute_raw_begin",
            ("thread_id=" + std::to_string(thread_id_) +
             "; address=" + std::to_string(next_address)).c_str());
      }
      kernel_state()->processor()->ExecuteRaw(thread_state_, next_address);
      if (texel_trace_guest_thread) {
        TexelIOSWindowDiagnosticCString(
            "xenios_guest_execute_raw_returned",
            ("thread_id=" + std::to_string(thread_id_) +
             "; address=" + std::to_string(next_address)).c_str());
      }
      next_address = 0;''',
    "XThread ExecuteRaw begin/return",
)
replace_once(
    xthread,
    '''X_STATUS XThread::Exit(int exit_code) {
  // This may only be called on the thread itself.''',
    '''X_STATUS XThread::Exit(int exit_code) {
  TexelIOSWindowDiagnosticCString(
      "xenios_guest_thread_exit",
      ("thread_id=" + std::to_string(thread_id_) +
       "; main=" + (main_thread_ ? "true" : "false") +
       "; exit_code=" + std::to_string(exit_code)).c_str());
  // This may only be called on the thread itself.''',
    "XThread::Exit",
)
replace_once(
    xthread,
    '''X_STATUS XThread::Terminate(int exit_code) {
  // Create() failed before giving it a host thread or fiber.''',
    '''X_STATUS XThread::Terminate(int exit_code) {
  TexelIOSWindowDiagnosticCString(
      "xenios_guest_thread_terminate",
      ("thread_id=" + std::to_string(thread_id_) +
       "; main=" + (main_thread_ ? "true" : "false") +
       "; exit_code=" + std::to_string(exit_code) +
       "; self=" + (XThread::IsInThread(this) ? "true" : "false")).c_str());
  // Create() failed before giving it a host thread or fiber.''',
    "XThread::Terminate",
)
replace_once(
    xthread,
    '''void XThread::Reenter(uint32_t address) {
  // Called when the game switches fiber stacks''',
    '''void XThread::Reenter(uint32_t address) {
  TexelIOSWindowDiagnosticCString(
      "xenios_guest_thread_reenter",
      ("thread_id=" + std::to_string(thread_id_) +
       "; target_address=" + std::to_string(address)).c_str());
  // Called when the game switches fiber stacks''',
    "XThread::Reenter",
)
replace_once(
    xthread,
    '''  // If we got here it means the execute completed without an exit being called.
  // Treat the return code as an implicit exit code (if desired).
  Exit(!want_exit_code ? 0 : exit_code);''',
    '''  // If we got here it means the execute completed without an exit being called.
  // Treat the return code as an implicit exit code (if desired).
  if (texel_trace_guest_thread) {
    TexelIOSWindowDiagnosticCString(
        "xenios_guest_execute_completed",
        ("thread_id=" + std::to_string(thread_id_) +
         "; exit_code=" + std::to_string(exit_code)).c_str());
  }
  Exit(!want_exit_code ? 0 : exit_code);''',
    "XThread guest execute completion",
)

# 6. Trace XeFu's transition from the kernel launcher into user-mode fibers.
usermode = ROOT / "kernel/xboxkrnl/xboxkrnl_usermode.cc"
declare_logger(usermode)
replace_once(
    usermode,
    """dword_result_t KeCreateUserMode_entry(dword_t unknown, lpvoid_t descriptor,
                                      const ppc_context_t& context) {
  // User code runs on its own host fibers, so the backend has to keep their""",
    """dword_result_t KeCreateUserMode_entry(dword_t unknown, lpvoid_t descriptor,
                                      const ppc_context_t& context) {
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_ke_create_user_mode_begin",
      ("descriptor=" + std::to_string(descriptor.guest_address())).c_str());
  // User code runs on its own host fibers, so the backend has to keep their""",
    "KeCreateUserMode entry",
)
replace_once(
    usermode,
    """  context->processor->set_code_fault_hook(&UserModeCodeFault);
  return X_STATUS_SUCCESS;
}""",
    """  context->processor->set_code_fault_hook(&UserModeCodeFault);
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_ke_create_user_mode_complete",
      "user page table, dynamic code, syscall and fault hooks enabled");
  return X_STATUS_SUCCESS;
}""",
    "KeCreateUserMode success",
)
replace_once(
    usermode,
    """dword_result_t KeEnterUserMode_entry(lpvoid_t user_context, dword_t handler,
                                     lpvoid_t nonvolatile_save, dword_t unknown,
                                     const ppc_context_t& context) {
  XThread* thread = XThread::GetCurrentThread();""",
    """dword_result_t KeEnterUserMode_entry(lpvoid_t user_context, dword_t handler,
                                     lpvoid_t nonvolatile_save, dword_t unknown,
                                     const ppc_context_t& context) {
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_ke_enter_user_mode_begin",
      ("user_context=" + std::to_string(user_context.guest_address()) +
       "; handler=" + std::to_string(uint32_t(handler))).c_str());
  XThread* thread = XThread::GetCurrentThread();""",
    "KeEnterUserMode entry",
)
replace_once(
    usermode,
    """  const uint32_t entry_address = xe::load_and_swap<uint32_t>(p + kContextIar);
  if (!guest_context->r[1]) {""",
    """  const uint32_t entry_address = xe::load_and_swap<uint32_t>(p + kContextIar);
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_ke_enter_user_mode_context",
      ("entry=" + std::to_string(entry_address) +
       "; stack=" + std::to_string(uint32_t(guest_context->r[1])) +
       "; handler=" + std::to_string(uint32_t(handler))).c_str());
  if (!guest_context->r[1]) {""",
    "KeEnterUserMode context",
)
replace_once(
    usermode,
    """    target->fiber->Restart();
  }
  user_mode->running = target;""",
    """    TexelIOSWindowDiagnosticCString(
        "xenios_xefu_user_fiber_restart",
        ("entry=" + std::to_string(entry_address)).c_str());
    target->fiber->Restart();
  }
  user_mode->running = target;""",
    "XeFu user fiber restart",
)
replace_once(
    usermode,
    """    thread->set_active_fiber(target->fiber.get());
    target->fiber->SwitchTo();
    if (!user_mode->restart_pending) {""",
    """    thread->set_active_fiber(target->fiber.get());
    TexelIOSWindowDiagnosticCString(
        "xenios_xefu_user_fiber_switch_begin",
        ("entry=" + std::to_string(target->entry_address)).c_str());
    target->fiber->SwitchTo();
    TexelIOSWindowDiagnosticCString(
        "xenios_xefu_user_fiber_switch_returned",
        ("leave_value=" + std::to_string(user_mode->leave_value) +
         "; restart_pending=" + (user_mode->restart_pending ? "true" : "false")).c_str());
    if (!user_mode->restart_pending) {""",
    "XeFu user fiber switch",
)
replace_once(
    usermode,
    """  thread->set_active_fiber(nullptr);
  return user_mode->leave_value;
}""",
    """  thread->set_active_fiber(nullptr);
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_ke_enter_user_mode_returned",
      ("leave_value=" + std::to_string(user_mode->leave_value)).c_str());
  return user_mode->leave_value;
}""",
    "KeEnterUserMode return",
)
replace_once(
    usermode,
    """void KeLeaveUserMode_entry(dword_t value) {
  XThread* thread = XThread::GetCurrentThread();""",
    """void KeLeaveUserMode_entry(dword_t value) {
  TexelIOSWindowDiagnosticCString(
      "xenios_xefu_ke_leave_user_mode",
      ("value=" + std::to_string(uint32_t(value))).c_str());
  XThread* thread = XThread::GetCurrentThread();""",
    "KeLeaveUserMode entry",
)

print("Installed XeFu dispatch, XEX load, kernel module, guest-thread, and user-mode transition diagnostics.")

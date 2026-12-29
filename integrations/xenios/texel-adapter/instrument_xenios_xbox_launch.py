#!/usr/bin/env python3
"""Instrument XeniOS original-Xbox dispatch and guest startup without changing routing."""
from pathlib import Path

def patch(path, old, new, label):
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected exactly one anchor for {label}, found {count}")
    path.write_text(source.replace(old, new, 1))
    print(f"Instrumented {label}")

emulator = Path("xenios/src/xenia/emulator.cc")
source = emulator.read_text()
decl = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
if decl not in source:
    anchor = '#include "xenia/emulator.h"\n'
    if source.count(anchor) != 1:
        raise SystemExit("Could not locate emulator diagnostic declaration anchor")
    source = source.replace(anchor, anchor + "\n" + decl, 1)
emulator.write_text(source)

patch(emulator,
'''  X_STATUS mount_result = X_STATUS_SUCCESS;

  switch (GetFileSignature(path)) {''',
'''  X_STATUS mount_result = X_STATUS_SUCCESS;
  const FileSignatureType signature = GetFileSignature(path);
  const auto file_info = xe::filesystem::GetInfo(path);
  std::string launch_detail =
      "extension=" + xe::path_to_utf8(path.extension()) +
      " signature=" + std::to_string(static_cast<int>(signature)) +
      " size=" + std::to_string(file_info ? file_info->total_size : 0);
  TexelIOSWindowDiagnosticCString("xenios_title_signature", launch_detail.c_str());

  switch (signature) {''',
"actual file signature before launch dispatch")

patch(emulator,
'''    case FileSignatureType::ZAR: {
      // An archive of an original Xbox disc has default.xbe and no default.xex.
      if (!vfs::ExtractZarMetadata(path) && vfs::ExtractXbeMetadata(path)) {
        return LaunchXboxOriginal(path, "default.xbe");
      }
      mount_result = MountPath(path, "\\\\Device\\\\Cdrom0");
      return mount_result ? mount_result : LaunchDiscArchive(path);
    } break;''',
'''    case FileSignatureType::ZAR: {
      // Preserve upstream routing exactly; report which metadata test selected it.
      const auto zar_metadata = vfs::ExtractZarMetadata(path);
      bool xbe_metadata_present = false;
      if (!zar_metadata) {
        xbe_metadata_present = vfs::ExtractXbeMetadata(path).has_value();
      }
      const bool original_xbox_archive = !zar_metadata && xbe_metadata_present;
      TexelIOSWindowDiagnosticCString(
          original_xbox_archive ? "xenios_zar_classified_original_xbox"
                                : "xenios_zar_classified_disc_archive",
          (std::string("zar_metadata=") + (zar_metadata ? "present" : "absent") +
           " xbe_metadata=" +
           (zar_metadata ? "not_checked" : (xbe_metadata_present ? "present" : "absent"))).c_str());
      if (original_xbox_archive) {
        return LaunchXboxOriginal(path, "default.xbe");
      }
      mount_result = MountPath(path, "\\\\Device\\\\Cdrom0");
      TexelIOSWindowDiagnosticCString(
          XSUCCEEDED(mount_result) ? "xenios_zar_mount_ok" : "xenios_zar_mount_failed",
          ("mount_status=" + std::to_string(static_cast<int>(mount_result))).c_str());
      const X_STATUS archive_status =
          mount_result ? mount_result : LaunchDiscArchive(path);
      TexelIOSWindowDiagnosticCString(
          XSUCCEEDED(archive_status) ? "xenios_zar_disc_archive_accepted"
                                     : "xenios_zar_disc_archive_failed",
          ("launch_status=" + std::to_string(static_cast<int>(archive_status))).c_str());
      return archive_status;
    } break;''',
"ZAR metadata classification and preserved archive route")

patch(emulator,
'''X_STATUS Emulator::LaunchXboxOriginal(const std::filesystem::path& path,
                                      std::string_view xbe_name) {
  // As on the console, xbox.xex picks the XeFu build for the game and launches
  // it with the game's path, unless a XeFu build is set to run every game.
  const std::filesystem::path launcher = xefu_path() / cvars::xefu_launcher;
  const auto launcher_info = xe::filesystem::GetInfo(launcher);''',
'''X_STATUS Emulator::LaunchXboxOriginal(const std::filesystem::path& path,
                                      std::string_view xbe_name) {
  // As on the console, xbox.xex picks the XeFu build for the game and launches
  // it with the game's path, unless a XeFu build is set to run every game.
  const std::filesystem::path effective_xefu_path = xefu_path();
  const std::filesystem::path launcher = effective_xefu_path / cvars::xefu_launcher;
  const auto launcher_info = xe::filesystem::GetInfo(launcher);
  const std::string xefu_detail =
      "xefu_directory=" + xe::path_to_utf8(effective_xefu_path) +
      " launcher=" + xe::path_to_utf8(launcher.filename()) +
      " launcher_exists=" +
      std::to_string(launcher_info &&
                     launcher_info->type == xe::filesystem::FileInfo::Type::kFile) +
      " xbe_name=" + std::string(xbe_name);
  TexelIOSWindowDiagnosticCString("xenios_xefu_launch_entered", xefu_detail.c_str());''',
"XeFu launch entry and launcher presence")

patch(emulator,
'''  InsertXboxGame(path);
  X_STATUS result = MountPath(launcher, "\\\\Device\\\\Package_0");
  return result ? result : LaunchXexFile(launcher);''',
'''  InsertXboxGame(path);
  TexelIOSWindowDiagnosticCString("xenios_xbox_original_launch_data_ready",
      ("xbe_path=" + xbe_path +
       " xbe_metadata=" + std::to_string(xbox_game_.has_value())).c_str());
  X_STATUS result = MountPath(launcher, "\\\\Device\\\\Package_0");
  TexelIOSWindowDiagnosticCString(
      XSUCCEEDED(result) ? "xenios_xefu_mount_ok" : "xenios_xefu_mount_failed",
      ("mount_status=" + std::to_string(static_cast<int>(result))).c_str());
  if (XFAILED(result)) {
    return result;
  }
  const X_STATUS launch_status = LaunchXexFile(launcher);
  TexelIOSWindowDiagnosticCString(
      XSUCCEEDED(launch_status) ? "xenios_xefu_xex_launch_accepted"
                                : "xenios_xefu_xex_launch_failed",
      ("launch_status=" + std::to_string(static_cast<int>(launch_status))).c_str());
  return launch_status;''',
"XeFu mount and xbox.xex launch result")

patch(emulator,
'''  X_STATUS result = CompleteLaunch(path, fs_path);

  if (XFAILED(result)) {''',
'''  TexelIOSWindowDiagnosticCString("xenios_launch_xex_file_entered",
      ("launcher=" + xe::path_to_utf8(file_name)).c_str());
  X_STATUS result = CompleteLaunch(path, fs_path);
  TexelIOSWindowDiagnosticCString(
      XSUCCEEDED(result) ? "xenios_complete_launch_ok" : "xenios_complete_launch_failed",
      ("complete_launch_status=" + std::to_string(static_cast<int>(result))).c_str());

  if (XFAILED(result)) {''',
"XEX module launch completion result")

patch(emulator,
'''  X_RESULT result = kernel_state_->FinishLoadingUserModule(module);
  if (XFAILED(result)) {''',
'''  TexelIOSWindowDiagnosticCString("xenios_user_module_loaded",
      ("title_id=" + std::to_string(module->title_id())).c_str());
  X_RESULT result = kernel_state_->FinishLoadingUserModule(module);
  TexelIOSWindowDiagnosticCString(
      XSUCCEEDED(result) ? "xenios_finish_loading_module_ok"
                         : "xenios_finish_loading_module_failed",
      ("finish_status=" + std::to_string(static_cast<int>(result))).c_str());
  if (XFAILED(result)) {''',
"guest module finish-loading result")

patch(emulator,
'''  auto main_thread = kernel_state_->LaunchModule(module);
  if (!main_thread) {''',
'''  TexelIOSWindowDiagnosticCString("xenios_kernel_launch_module_begin",
      ("title_id=" + std::to_string(title_id_.value()) +
       " title=" + title_name_).c_str());
  auto main_thread = kernel_state_->LaunchModule(module);
  TexelIOSWindowDiagnosticCString(
      main_thread ? "xenios_kernel_launch_module_ok"
                  : "xenios_kernel_launch_module_failed",
      main_thread ? "Guest main thread created" : "KernelState::LaunchModule returned null");
  if (!main_thread) {''',
"guest main-thread creation result")

print("Original Xbox/XeFu launch diagnostics installed; launch decisions and return values remain unchanged.")

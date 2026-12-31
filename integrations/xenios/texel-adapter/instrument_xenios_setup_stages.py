#!/usr/bin/env python3
"""Add low-overhead stage markers around XeniOS emulator initialization."""
from pathlib import Path

def replace_once(path, old, new, label):
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected exactly one anchor for {label}, found {count}")
    path.write_text(source.replace(old, new, 1))
    print(f"Instrumented {label}")

emulator = Path("xenios/src/xenia/emulator.cc")
decl = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
source = emulator.read_text()
if decl not in source:
    anchor = '#include "xenia/emulator.h"\n'
    if source.count(anchor) != 1:
        raise SystemExit("Could not locate emulator diagnostic declaration anchor")
    source = source.replace(anchor, anchor + "\n" + decl, 1)
    emulator.write_text(source)

# The order is intentional: the last emitted event identifies the stage that
# did not return when Setup freezes.
patches = [
(
'''  XELOGI("{}: Initializing Memory...", __func__);''',
'''  TexelIOSWindowDiagnosticCString("xenios_setup_memory_begin", "Memory::Initialize entered");
  XELOGI("{}: Initializing Memory...", __func__);''',
"memory initialization begin",
),
(
'''  XELOGI("{}: Initializing Exports...", __func__);''',
'''  TexelIOSWindowDiagnosticCString("xenios_setup_memory_complete", "Memory::Initialize succeeded");
  TexelIOSWindowDiagnosticCString("xenios_setup_exports_begin", "Creating CPU export resolver");
  XELOGI("{}: Initializing Exports...", __func__);''',
"memory completion and exports begin",
),
(
'''  XELOGI("{}: Initializing Processor...", __func__);''',
'''  TexelIOSWindowDiagnosticCString(
      backend ? "xenios_setup_cpu_backend_selected" : "xenios_setup_cpu_backend_missing",
      use_interpreter_ || cvars::cpu == "interp" ? "interpreter" :
          (cvars::cpu == "a64" ? "a64" : cvars::cpu.c_str()));
  TexelIOSWindowDiagnosticCString("xenios_setup_processor_begin", "Processor::Setup entered");
  XELOGI("{}: Initializing Processor...", __func__);''',
"processor initialization begin",
),
(
'''  // Input system persists across relaunch — SDL requires init/quit on the
  // same thread, so drivers are attached here on the emulator thread.''',
'''  TexelIOSWindowDiagnosticCString("xenios_setup_processor_complete", "Processor::Setup succeeded");
  // Input system persists across relaunch — SDL requires init/quit on the
  // same thread, so drivers are attached here on the emulator thread.''',
"processor initialization complete",
),
(
'''    XELOGI("{}: Initializing HID...", __func__);''',
'''    TexelIOSWindowDiagnosticCString("xenios_setup_hid_begin", "InputSystem and input drivers setup entered");
    XELOGI("{}: Initializing HID...", __func__);''',
"HID initialization begin",
),
(
'''    if (const X_STATUS result = input_system_->Setup(); result) {
      return result;
    }''',
'''    if (const X_STATUS result = input_system_->Setup(); result) {
      TexelIOSWindowDiagnosticCString("xenios_setup_hid_failed",
          ("InputSystem::Setup status=" + std::to_string(static_cast<int>(result))).c_str());
      return result;
    }
    TexelIOSWindowDiagnosticCString("xenios_setup_hid_complete", "InputSystem::Setup succeeded");''',
"HID initialization result",
),
(
'''  if (!host_media_session_) {
    host_media_session_ = apu::HostMediaSession::Create();
  }''',
'''  if (!host_media_session_) {
    TexelIOSWindowDiagnosticCString("xenios_setup_host_media_begin", "Creating host media session");
    host_media_session_ = apu::HostMediaSession::Create();
    TexelIOSWindowDiagnosticCString(
        host_media_session_ ? "xenios_setup_host_media_complete" : "xenios_setup_host_media_unavailable",
        "Host media session creation returned");
  }''',
"host media session",
),
(
'''  XELOGI("{}: Initializing VFS...", __func__);''',
'''  TexelIOSWindowDiagnosticCString("xenios_setup_vfs_begin", "Creating virtual filesystem and patcher");
  XELOGI("{}: Initializing VFS...", __func__);''',
"VFS initialization begin",
),
(
'''  XELOGI("{}: Initializing Kernel...", __func__);''',
'''  TexelIOSWindowDiagnosticCString("xenios_setup_vfs_complete", "VFS and patcher objects created");
  TexelIOSWindowDiagnosticCString("xenios_setup_kernel_begin", "Creating kernel state and loading HLE modules");
  XELOGI("{}: Initializing Kernel...", __func__);''',
"kernel initialization begin",
),
(
'''  ExceptionHandler::Install(Emulator::ExceptionCallbackThunk, this);

  return X_STATUS_SUCCESS;''',
'''  TexelIOSWindowDiagnosticCString("xenios_setup_kernel_complete", "Kernel state and HLE modules initialized");
  TexelIOSWindowDiagnosticCString("xenios_setup_exception_handler_begin", "Installing host exception handler");
  ExceptionHandler::Install(Emulator::ExceptionCallbackThunk, this);
  TexelIOSWindowDiagnosticCString("xenios_setup_complete", "Emulator::Setup completed successfully");

  return X_STATUS_SUCCESS;''',
"kernel and complete setup",
),
(
'''    XELOGI("{}: Starting graphics_system...", __func__);''',
'''    TexelIOSWindowDiagnosticCString("xenios_setup_metal_begin", "GraphicsSystem::Setup entered");
    XELOGI("{}: Starting graphics_system...", __func__);''',
"Metal graphics setup begin",
),
(
'''    if (result) {
      XELOGE("{}: Failed to setup graphics_system!", __func__);
      return result;
    }''',
'''    if (result) {
      TexelIOSWindowDiagnosticCString("xenios_setup_metal_failed",
          ("GraphicsSystem::Setup status=" + std::to_string(static_cast<int>(result))).c_str());
      XELOGE("{}: Failed to setup graphics_system!", __func__);
      return result;
    }
    TexelIOSWindowDiagnosticCString("xenios_setup_metal_complete", "GraphicsSystem::Setup succeeded");''',
"Metal graphics setup result",
),
(
'''    XELOGI("{}: Starting audio_system...", __func__);''',
'''    TexelIOSWindowDiagnosticCString("xenios_setup_audio_begin", "AudioSystem::Setup entered");
    XELOGI("{}: Starting audio_system...", __func__);''',
"audio setup begin",
),
(
'''    if (result) {
      XELOGE("{}: Failed to setup audio_system!", __func__);
      return result;
    }''',
'''    if (result) {
      TexelIOSWindowDiagnosticCString("xenios_setup_audio_failed",
          ("AudioSystem::Setup status=" + std::to_string(static_cast<int>(result))).c_str());
      XELOGE("{}: Failed to setup audio_system!", __func__);
      return result;
    }
    TexelIOSWindowDiagnosticCString("xenios_setup_audio_complete", "AudioSystem::Setup succeeded");''',
"audio setup result",
),
]

for old, new, label in patches:
    replace_once(emulator, old, new, label)

replace_once(
    emulator,
    '''  if (!memory_->Initialize()) {
    XELOGE("{}: Cannot initalize memory!", __func__);
    return X_STATUS_UNSUCCESSFUL;
  }''',
    '''  if (!memory_->Initialize()) {
    TexelIOSWindowDiagnosticCString("xenios_setup_memory_failed", "Memory::Initialize returned false");
    XELOGE("{}: Cannot initalize memory!", __func__);
    return X_STATUS_UNSUCCESSFUL;
  }''',
    "memory initialization failure",
)

replace_once(
    emulator,
    '''  if (!processor_->Setup(std::move(backend))) {
    XELOGE("{}: Cannot initalize processor!", __func__);
    return X_STATUS_UNSUCCESSFUL;
  }''',
    '''  if (!processor_->Setup(std::move(backend))) {
    TexelIOSWindowDiagnosticCString("xenios_setup_processor_failed", "Processor::Setup returned false");
    XELOGE("{}: Cannot initalize processor!", __func__);
    return X_STATUS_UNSUCCESSFUL;
  }''',
    "processor initialization failure",
)

# The same core sources are also used by host-side build tools. Keep diagnostic
# calls linked only in the iOS framework; host tools compile them as no-ops.
diag_macro = (
    "#if !XE_PLATFORM_IOS\n"
    "#define TexelIOSWindowDiagnosticCString(event, detail) ((void)0)\n"
    "#endif\n"
)
for diagnostic_path in (
    emulator,
    Path("xenios/src/xenia/kernel/xam/xam_info.cc"),
    Path("xenios/src/xenia/kernel/kernel_state.cc"),
):
    diagnostic_source = diagnostic_path.read_text()
    if decl in diagnostic_source and diag_macro not in diagnostic_source:
        diagnostic_source = diagnostic_source.replace(decl, decl + "\n" + diag_macro, 1)
        diagnostic_path.write_text(diagnostic_source)

processor = Path("xenios/src/xenia/cpu/processor.cc")
processor_source = processor.read_text()
if decl not in processor_source:
    include_anchor = '#include "xenia/cpu/processor.h"\n'
    if processor_source.count(include_anchor) != 1:
        raise SystemExit("Could not locate processor diagnostic declaration anchor")
    processor_source = processor_source.replace(include_anchor, include_anchor + "\n" + decl, 1)
if diag_macro not in processor_source:
    processor_source = processor_source.replace(decl, decl + "\n" + diag_macro, 1)
processor.write_text(processor_source)

replace_once(
    processor,
    '''  if (!backend->Initialize(this)) {
    return false;
  }
  if (!frontend->Initialize()) {
    return false;
  }''',
    '''  TexelIOSWindowDiagnosticCString("xenios_setup_backend_initialize_begin",
      "CPU backend Initialize entered");
  if (!backend->Initialize(this)) {
    TexelIOSWindowDiagnosticCString("xenios_setup_backend_initialize_failed",
        "CPU backend Initialize returned false");
    return false;
  }
  TexelIOSWindowDiagnosticCString("xenios_setup_backend_initialize_complete",
      "CPU backend Initialize succeeded");
  TexelIOSWindowDiagnosticCString("xenios_setup_frontend_initialize_begin",
      "PPC frontend Initialize entered");
  if (!frontend->Initialize()) {
    TexelIOSWindowDiagnosticCString("xenios_setup_frontend_initialize_failed",
        "PPC frontend Initialize returned false");
    return false;
  }
  TexelIOSWindowDiagnosticCString("xenios_setup_frontend_initialize_complete",
      "PPC frontend Initialize succeeded");''',
    "CPU backend and PPC frontend initialization",
)

print("XeniOS Setup stage diagnostics installed without changing initialization order or return values.")

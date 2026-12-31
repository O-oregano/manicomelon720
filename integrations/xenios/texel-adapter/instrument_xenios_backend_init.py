#!/usr/bin/env python3
"""Add failure-localized diagnostics for the iOS A64/JIT backend.

Only emits diagnostic events. It does not change backend selection, JIT policy,
memory mappings, generated code, or initialization return values.
"""
from pathlib import Path

DECL = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
MACRO = (
    "#if !XE_PLATFORM_IOS\n"
    "#define TexelIOSWindowDiagnosticCString(event, detail) ((void)0)\n"
    "#endif\n"
)


def install_decl(path: Path, anchor: str, platform_include: str) -> None:
    source = path.read_text()
    if platform_include not in source:
        if source.count(anchor) != 1:
            raise SystemExit(f"{path}: platform include anchor not unique")
        source = source.replace(anchor, anchor + platform_include, 1)
    source = source.replace(DECL + "\n" + MACRO, "")
    source = source.replace(DECL, "")
    source = source.replace(MACRO, "")
    if source.count(platform_include) != 1:
        raise SystemExit(f"{path}: expected one platform include")
    source = source.replace(platform_include, platform_include + "\n" + DECL + "\n" + MACRO, 1)
    path.write_text(source)


def replace_once(path: Path, old: str, new: str, label: str) -> None:
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected exactly one anchor for {label}, found {count}")
    path.write_text(source.replace(old, new, 1))
    print(f"Instrumented {label}")


a64 = Path("xenios/src/xenia/cpu/backend/a64/a64_backend.cc")
install_decl(a64, '#include "xenia/cpu/backend/a64/a64_backend.h"\n',
             '#include "xenia/base/platform.h"\n')
replace_once(
    a64,
    """bool A64Backend::Initialize(Processor* processor) {
  if (!Backend::Initialize(processor)) {
    return false;
  }""",
    """bool A64Backend::Initialize(Processor* processor) {
  TexelIOSWindowDiagnosticCString("xenios_a64_backend_initialize_begin",
                                  "A64Backend::Initialize entered");
  if (!Backend::Initialize(processor)) {
    TexelIOSWindowDiagnosticCString("xenios_a64_backend_base_initialize_failed",
                                    "Backend::Initialize returned false");
    return false;
  }
  TexelIOSWindowDiagnosticCString("xenios_a64_backend_base_initialize_complete",
                                  "Backend::Initialize succeeded");""",
    "A64 backend entry and base initialization",
)
replace_once(
    a64,
    """  code_cache_->set_allow_fast_indirection(guest_trampolines_sub4gb_);
  if (!code_cache_->Initialize()) {
    XELOGE("A64Backend: Failed to initialize code cache");""",
    """  code_cache_->set_allow_fast_indirection(guest_trampolines_sub4gb_);
  TexelIOSWindowDiagnosticCString("xenios_a64_code_cache_initialize_begin",
                                  "A64 code cache initialization entered");
  if (!code_cache_->Initialize()) {
    TexelIOSWindowDiagnosticCString("xenios_a64_code_cache_initialize_failed",
                                    "A64 code cache Initialize returned false");
    XELOGE("A64Backend: Failed to initialize code cache");""",
    "A64 code cache initialization result",
)
replace_once(
    a64,
    """  // Expose the code cache to the base Backend class.
  Backend::code_cache_ = code_cache_.get();""",
    """  TexelIOSWindowDiagnosticCString("xenios_a64_code_cache_initialize_complete",
                                  "A64 code cache Initialize succeeded");
  // Expose the code cache to the base Backend class.
  Backend::code_cache_ = code_cache_.get();""",
    "A64 code cache success",
)
replace_once(
    a64,
    """  // Generate thunks using ARM64 assembler.
  XbyakA64Allocator allocator;""",
    """  // Generate thunks using ARM64 assembler.
  TexelIOSWindowDiagnosticCString("xenios_a64_thunk_generation_begin",
                                  "Generating ARM64 host/guest thunks");
  XbyakA64Allocator allocator;""",
    "A64 thunk generation begin",
)
replace_once(
    a64,
    """  if (!host_to_guest_thunk_ || !guest_to_host_thunk_ ||
      !guest_to_host_thunk_no_vec_ || !resolve_function_thunk_) {
    XELOGE("A64Backend: Failed to generate thunks");""",
    """  if (!host_to_guest_thunk_ || !guest_to_host_thunk_ ||
      !guest_to_host_thunk_no_vec_ || !resolve_function_thunk_) {
    const std::string detail =
        std::string("host_to_guest=") + (host_to_guest_thunk_ ? "ok" : "null") +
        " guest_to_host=" + (guest_to_host_thunk_ ? "ok" : "null") +
        " guest_to_host_no_vec=" + (guest_to_host_thunk_no_vec_ ? "ok" : "null") +
        " resolve=" + (resolve_function_thunk_ ? "ok" : "null");
    TexelIOSWindowDiagnosticCString("xenios_a64_thunk_generation_failed",
                                    detail.c_str());
    XELOGE("A64Backend: Failed to generate thunks");""",
    "A64 thunk failure details",
)
replace_once(
    a64,
    """  if (cvars::a64_enable_host_guest_stack_synchronization) {""",
    """  TexelIOSWindowDiagnosticCString("xenios_a64_thunk_generation_complete",
                                  "Required ARM64 thunks generated");
  if (cvars::a64_enable_host_guest_stack_synchronization) {""",
    "A64 thunk generation success",
)
replace_once(
    a64,
    """  return true;
}

bool A64Backend::DumpCodeMap""",
    """  TexelIOSWindowDiagnosticCString("xenios_a64_backend_initialize_complete",
                                  "A64Backend::Initialize succeeded");
  return true;
}

bool A64Backend::DumpCodeMap""",
    "A64 backend initialization complete",
)

jit = Path("xenios/src/xenia/cpu/backend/jit_memory_ios.cc")
install_decl(jit, '#include "xenia/cpu/backend/jit_memory_ios.h"\n',
             '#include "xenia/base/platform.h"\n')
replace_once(
    jit,
    """    if (state.in_use || (state.initialized && state.size != size)) {
      XELOGE("iOS JIT mapping is already in use or has a different size");
      return false;
    }""",
    """    if (state.in_use || (state.initialized && state.size != size)) {
      const std::string detail =
          std::string("in_use=") + (state.in_use ? "1" : "0") +
          " initialized=" + (state.initialized ? "1" : "0") +
          " existing_size=" + std::to_string(state.size) +
          " requested_size=" + std::to_string(size);
      TexelIOSWindowDiagnosticCString("xenios_ios_jit_mapping_state_conflict",
                                      detail.c_str());
      XELOGE("iOS JIT mapping is already in use or has a different size");
      return false;
    }""",
    "persistent JIT state conflict",
)
replace_once(
    jit,
    """        if (!write) {
          state.refused = true;
          return false;
        }""",
    """        if (!write) {
          TexelIOSWindowDiagnosticCString("xenios_ios_jit_write_alias_repair_failed",
                                          "Could not remap persistent writable alias");
          state.refused = true;
          return false;
        }""",
    "persistent JIT alias repair failure",
)
replace_once(
    jit,
    """    const bool prepare = IOSNeedsToolPreparation();
    if (prepare && !IsDebuggerAttached()) {""",
    """    const bool prepare = IOSNeedsToolPreparation();
    {
      const std::string detail =
          std::string("prepare=") + (prepare ? "1" : "0") +
          " debugger_attached=" + (IsDebuggerAttached() ? "1" : "0") +
          " txm=" + (IOSHasTXM() ? "1" : "0") +
          " os_major=" + std::to_string(IOSProductMajorVersion()) +
          " size=" + std::to_string(size);
      TexelIOSWindowDiagnosticCString("xenios_ios_jit_prepare_policy", detail.c_str());
    }
    if (prepare && !IsDebuggerAttached()) {""",
    "JIT preparation policy",
)
replace_once(
    jit,
    """      XELOGE(
          "iOS JIT: the JIT tool detached before the code region was "
          "prepared");
      return false;""",
    """      TexelIOSWindowDiagnosticCString("xenios_ios_jit_tool_detached",
                                      "Tool preparation required but debugger is not attached");
      XELOGE(
          "iOS JIT: the JIT tool detached before the code region was "
          "prepared");
      return false;""",
    "JIT tool detached failure",
)
replace_once(
    jit,
    """    if (execute == MAP_FAILED) {
      XELOGW("iOS JIT persistent dual-map setup (RX base) failed");""",
    """    if (execute == MAP_FAILED) {
      TexelIOSWindowDiagnosticCString("xenios_ios_jit_execute_mapping_failed",
                                      "Could not allocate executable mapping");
      XELOGW("iOS JIT persistent dual-map setup (RX base) failed");""",
    "JIT executable mapping failure",
)
replace_once(
    jit,
    """    if (prepare && !MaybeRequestExternalJitPrepare(execute, size)) {
      XELOGW("iOS JIT: persistent external prepare request failed");
    }""",
    """    if (prepare && !MaybeRequestExternalJitPrepare(execute, size)) {
      TexelIOSWindowDiagnosticCString("xenios_ios_jit_external_prepare_failed",
                                      "External JIT prepare request failed; setup continues");
      XELOGW("iOS JIT: persistent external prepare request failed");
    } else if (prepare) {
      TexelIOSWindowDiagnosticCString("xenios_ios_jit_external_prepare_complete",
                                      "External JIT prepare request succeeded");
    }""",
    "external JIT prepare result",
)
replace_once(
    jit,
    """    if (!write) {
      munmap(execute, size);
      state.refused = true;""",
    """    if (!write) {
      TexelIOSWindowDiagnosticCString("xenios_ios_jit_write_alias_failed",
                                      "Could not create writable alias for executable mapping");
      munmap(execute, size);
      state.refused = true;""",
    "JIT writable alias failure",
)
replace_once(
    jit,
    """    XELOGI(
        "iOS JIT persistent dual-mapping active: execute={:p} write={:p} "
        "prepared={} identity_checkable={}", """,
    """    const std::string detail =
        std::string("prepared=") + (prepare ? "1" : "0") +
        " identity_checkable=" + (state.identity_checkable ? "1" : "0") +
        " size=" + std::to_string(size);
    TexelIOSWindowDiagnosticCString("xenios_ios_jit_mapping_active", detail.c_str());
    XELOGI(
        "iOS JIT persistent dual-mapping active: execute={:p} write={:p} "
        "prepared={} identity_checkable={}", """,
    "JIT mapping active",
)
replace_once(
    jit,
    """bool IOSJitMemory::Initialize(size_t size, uint8_t*& execute_base,
                              uint8_t*& write_base) {
  if (impl_->write || !size) {
    return false;
  }""",
    """bool IOSJitMemory::Initialize(size_t size, uint8_t*& execute_base,
                              uint8_t*& write_base) {
  TexelIOSWindowDiagnosticCString("xenios_ios_jit_initialize_begin",
                                  ("requested_size=" + std::to_string(size)).c_str());
  if (impl_->write || !size) {
    TexelIOSWindowDiagnosticCString("xenios_ios_jit_initialize_invalid_state",
                                    "Existing write mapping or zero requested size");
    return false;
  }""",
    "iOS JIT initialize entry",
)
replace_once(
    jit,
    """  if (!Impl::AcquireIOSPersistentGeneratedCodeMapping(
          impl_->execute, impl_->write, impl_->size)) {
    return false;
  }
  execute_base = impl_->execute;""",
    """  if (!Impl::AcquireIOSPersistentGeneratedCodeMapping(
          impl_->execute, impl_->write, impl_->size)) {
    TexelIOSWindowDiagnosticCString("xenios_ios_jit_initialize_failed",
                                    "AcquireIOSPersistentGeneratedCodeMapping returned false");
    return false;
  }
  TexelIOSWindowDiagnosticCString("xenios_ios_jit_initialize_complete",
                                  "iOS JIT executable and writable views acquired");
  execute_base = impl_->execute;""",
    "iOS JIT initialize result",
)

print("Installed A64/JIT failure-localization diagnostics; no execution policy or return path changed.")

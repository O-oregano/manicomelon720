#!/usr/bin/env python3
"""Add low-overhead Xbox guest progress and Metal swap diagnostics for iOS.

This script changes diagnostics only. It does not alter platform routing,
thread scheduling, CPU execution, GPU commands, or presenter behavior.
"""
from pathlib import Path

DECL = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
MACRO = (
    "#if !XE_PLATFORM_IOS\n"
    "#define TexelIOSWindowDiagnosticCString(event, detail) ((void)0)\n"
    "#endif\n"
)


def ensure_diagnostic(path: Path, include_anchor: str) -> None:
    source = path.read_text()
    platform_include = '#include "xenia/base/platform.h"\n'
    if platform_include not in source:
        if source.count(include_anchor) != 1:
            raise SystemExit(f"{path}: platform include anchor not unique")
        source = source.replace(include_anchor, include_anchor + platform_include, 1)
    # The earlier Setup-stage adapter inserted this declaration before the
    # platform header in processor.cc. Relocate the whole guard after the
    # header so XE_PLATFORM_IOS is defined before it is tested.
    source = source.replace(DECL + "\n" + MACRO, "")
    source = source.replace(DECL, "")
    source = source.replace(MACRO, "")
    if source.count(platform_include) != 1:
        raise SystemExit(f"{path}: platform include anchor not unique for declaration")
    source = source.replace(platform_include, platform_include + "\n" + DECL + "\n" + MACRO, 1)
    path.write_text(source)


def replace_once(path: Path, old: str, new: str, label: str) -> None:
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected exactly one anchor for {label}, found {count}")
    path.write_text(source.replace(old, new, 1))
    print(f"Instrumented {label}")


processor = Path("xenios/src/xenia/cpu/processor.cc")
source = processor.read_text()
if "#include <atomic>" not in source:
    source = source.replace("#include <algorithm>\n", "#include <algorithm>\n#include <atomic>\n", 1)
    processor.write_text(source)
ensure_diagnostic(processor, '#include "xenia/cpu/processor.h"\n')
replace_once(
    processor,
    """bool Processor::Execute(ThreadState* thread_state, uint32_t address) {
  SCOPE_profile_cpu_f("cpu");""",
    """bool Processor::Execute(ThreadState* thread_state, uint32_t address) {
  SCOPE_profile_cpu_f("cpu");
  // Function-dispatch samples are intentionally sparse: this counts entries
  // into translated guest functions, not individual PPC instructions.
  static std::atomic<uint64_t> texel_guest_function_entries{0};
  const uint64_t texel_entry =
      texel_guest_function_entries.fetch_add(1, std::memory_order_relaxed) + 1;
  if ((texel_entry & 0xFF) == 1) {
    const std::string detail =
        "entries=" + std::to_string(texel_entry) +
        " tid=" + std::to_string(thread_state->thread_id()) +
        " address=" + fmt::format("{:08X}", address);
    TexelIOSWindowDiagnosticCString("xenios_guest_function_dispatch_sample",
                                    detail.c_str());
  }""",
    "sparse PPC guest function dispatch samples",
)

scheduler = Path("xenios/src/xenia/kernel/guest_scheduler.cc")
ensure_diagnostic(scheduler, '#include "xenia/kernel/guest_scheduler.h"\n')
replace_once(
    scheduler,
    """  auto& links = next->scheduler_links();
  if (!links.has_run) {""",
    """  auto& links = next->scheduler_links();
  static std::atomic<uint64_t> texel_guest_switches{0};
  const uint64_t texel_switch =
      texel_guest_switches.fetch_add(1, std::memory_order_relaxed) + 1;
  if ((texel_switch & 0x7F) == 1) {
    const std::string detail =
        "switches=" + std::to_string(texel_switch) +
        " cpu=" + std::to_string(t_current_cpu) +
        " tid=" + std::to_string(next->thread_id()) +
        " name=" + next->thread_name();
    TexelIOSWindowDiagnosticCString("xenios_guest_scheduler_switch_sample",
                                    detail.c_str());
  }
  if (!links.has_run) {""",
    "sparse guest scheduler switch samples",
)

gpu = Path("xenios/src/xenia/gpu/metal/metal_command_processor.cc")
ensure_diagnostic(gpu, '#include "xenia/gpu/metal/metal_command_processor.h"\n')
replace_once(
    gpu,
    """void MetalCommandProcessor::IssueSwap(uint32_t frontbuffer_ptr,
                                      uint32_t frontbuffer_width,
                                      uint32_t frontbuffer_height) {
  SCOPE_profile_cpu_f("gpu");""",
    """void MetalCommandProcessor::IssueSwap(uint32_t frontbuffer_ptr,
                                      uint32_t frontbuffer_width,
                                      uint32_t frontbuffer_height) {
  SCOPE_profile_cpu_f("gpu");
  static std::atomic<uint64_t> texel_swap_count{0};
  const uint64_t texel_swap =
      texel_swap_count.fetch_add(1, std::memory_order_relaxed) + 1;
  const bool texel_log_swap = (texel_swap % 30) == 1;
  if (texel_log_swap) {
    const std::string detail =
        "swaps=" + std::to_string(texel_swap) +
        " frontbuffer=" + fmt::format("{:08X}", frontbuffer_ptr) +
        " guest_size=" + std::to_string(frontbuffer_width) + "x" +
        std::to_string(frontbuffer_height);
    TexelIOSWindowDiagnosticCString("xenios_gpu_swap_sample", detail.c_str());
  }""",
    "sparse guest GPU swap samples",
)
replace_once(
    gpu,
    """  if (!presenter) {
    return;
  }
  if (source_texture && !gamma_ramp_up_to_date_) {""",
    """  if (!presenter) {
    if (texel_log_swap) {
      TexelIOSWindowDiagnosticCString("xenios_gpu_swap_presenter_missing",
                                      "IssueSwap has no MetalPresenter");
    }
    return;
  }
  if (source_texture && !gamma_ramp_up_to_date_) {""",
    "missing Metal presenter result",
)
replace_once(
    gpu,
    """  if (!source_texture) {
    static bool missing_swap_logged = false;""",
    """  if (!source_texture) {
    if (texel_log_swap) {
      const std::string detail =
          "swap=" + std::to_string(texel_swap) +
          " output_size=" + std::to_string(output_width) + "x" +
          std::to_string(output_height) +
          " frontbuffer=" + fmt::format("{:08X}", frontbuffer_ptr);
      TexelIOSWindowDiagnosticCString("xenios_gpu_swap_texture_missing",
                                      detail.c_str());
    }
    static bool missing_swap_logged = false;""",
    "missing swap texture result",
)
replace_once(
    gpu,
    """  guest_frames_presented.fetch_add(1, std::memory_order_relaxed);
  presenter->RefreshGuestOutput(
      output_width, output_height, aspect.first, aspect.second,
      [&](ui::Presenter::GuestOutputRefreshContext& context) {""",
    """  guest_frames_presented.fetch_add(1, std::memory_order_relaxed);
  bool texel_copy_success = false;
  const bool texel_output_active = presenter->RefreshGuestOutput(
      output_width, output_height, aspect.first, aspect.second,
      [&](ui::Presenter::GuestOutputRefreshContext& context) {""",
    "guest output refresh result capture",
)
replace_once(
    gpu,
    """        bool copy_success = presenter->CopyTextureToGuestOutput(
            source_texture, metal_context.resource_uav_capable(), output_width,
            output_height, force_swap_rb, use_pwl_gamma_ramp, swap_color_space_,
            fxaa, &submission_id);
        if (copy_success && submission_id) {""",
    """        bool copy_success = presenter->CopyTextureToGuestOutput(
            source_texture, metal_context.resource_uav_capable(), output_width,
            output_height, force_swap_rb, use_pwl_gamma_ramp, swap_color_space_,
            fxaa, &submission_id);
        texel_copy_success = copy_success;
        if (copy_success && submission_id) {""",
    "guest output texture copy result capture",
)
replace_once(
    gpu,
    """        return copy_success;
      });
}

void MetalCommandProcessor::OnPrimaryBufferEnd() {""",
    """        return copy_success;
      });
  if (texel_log_swap) {
    const std::string detail =
        "swap=" + std::to_string(texel_swap) +
        " texture=" + std::to_string(source_texture->width()) + "x" +
        std::to_string(source_texture->height()) +
        " output=" + std::to_string(output_width) + "x" +
        std::to_string(output_height) +
        " copy=" + (texel_copy_success ? "ok" : "failed") +
        " mailbox=" + (texel_output_active ? "published" : "inactive_or_failed");
    TexelIOSWindowDiagnosticCString("xenios_gpu_guest_output_result",
                                    detail.c_str());
  }
}

void MetalCommandProcessor::OnPrimaryBufferEnd() {""",
    "guest output mailbox publication result",
)

print("Guest-progress and GPU diagnostics installed; emulation behavior and routing unchanged.")

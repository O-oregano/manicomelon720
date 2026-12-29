#!/usr/bin/env python3
"""Add an explicit Texel platform hint to XeniOS without changing auto-detection."""
from pathlib import Path

def replace_once(path, old, new, label):
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{path}: expected one anchor for {label}, found {count}")
    path.write_text(source.replace(old, new, 1))
    print(f"Patched {label}")

header = Path("xenios/src/xenia/emulator.h")
source = header.read_text()
replace_once(
    header,
    "  X_STATUS LaunchPath(const std::filesystem::path& path,\n"
    "                      std::string_view package_path = {});",
    "  enum class LaunchPlatformHint : uint8_t {\n"
    "    kAuto = 0,\n"
    "    kXboxOriginal = 1,\n"
    "    kXbox360 = 2,\n"
    "  };\n"
    "  X_STATUS LaunchPath(\n"
    "      const std::filesystem::path& path,\n"
    "      std::string_view package_path = {},\n"
    "      LaunchPlatformHint platform_hint = LaunchPlatformHint::kAuto);",
    "Emulator platform-hint declaration",
)

source_path = Path("xenios/src/xenia/emulator.cc")
replace_once(
    source_path,
    "X_STATUS Emulator::LaunchPath(const std::filesystem::path& path,\n"
    "                              std::string_view package_path) {",
    "X_STATUS Emulator::LaunchPath(\n"
    "    const std::filesystem::path& path, std::string_view package_path,\n"
    "    LaunchPlatformHint platform_hint) {",
    "Emulator platform-hint implementation signature",
)
replace_once(
    source_path,
    "  if (!package_path.empty()) {",
    "  if (platform_hint == LaunchPlatformHint::kXboxOriginal) {\n"
    "    const std::string extension = xe::path_to_utf8(path.extension());\n"
    "    std::string xbe_name = \"default.xbe\";\n"
    "    if (xe::utf8::equal_case(extension, \".xbe\")) {\n"
    "      xbe_name = path.filename().string();\n"
    "    }\n"
    "    const std::string dispatch_detail =\n"
    "        \"path=\" + xe::path_to_utf8(path) +\n"
    "        \" extension=\" + extension +\n"
    "        \" storage_root=\" + xe::path_to_utf8(storage_root_) +\n"
    "        \" xefu_path=\" + xe::path_to_utf8(xefu_path()) +\n"
    "        \" cvar_xefu_path=\" + xe::path_to_utf8(cvars::xefu_path) +\n"
    "        \" launcher=\" + cvars::xefu_launcher;\n"
    "    TexelIOSWindowDiagnosticCString(\n"
    "        \"xenios_forced_xbox_original_dispatch\", dispatch_detail.c_str());\n"
    "    XELOGI(\"Texel platform hint: original Xbox; launching through XeFu\");\n"
    "    return LaunchXboxOriginal(path, xbe_name);\n"
    "  }\n"
    "  if (!package_path.empty()) {",
    "forced original Xbox dispatch with effective storage and launcher diagnostics",
)
replace_once(
    source_path,
    "      if (header && header->content_metadata.content_type.get() ==\n"
    "                        XContentType::kXboxTitle) {",
    "      if (platform_hint != LaunchPlatformHint::kXbox360 && header &&\n"
    "          header->content_metadata.content_type.get() ==\n"
    "              XContentType::kXboxTitle) {",
    "Xbox 360 STFS route isolation",
)
replace_once(
    source_path,
    "      if (IsXboxOriginalDisc(path)) {",
    "      if (platform_hint != LaunchPlatformHint::kXbox360 &&\n"
    "          IsXboxOriginalDisc(path)) {",
    "Xbox 360 XISO route isolation",
)
replace_once(
    source_path,
    "    case FileSignatureType::XBE: {\n"
    "      return LaunchXboxOriginal(path, xe::path_to_utf8(path.filename()));",
    "    case FileSignatureType::XBE: {\n"
    "      if (platform_hint == LaunchPlatformHint::kXbox360) {\n"
    "        return X_STATUS_NOT_SUPPORTED;\n"
    "      }\n"
    "      return LaunchXboxOriginal(path, xe::path_to_utf8(path.filename()));",
    "XBE platform guard",
)
replace_once(
    source_path,
    "      if (original_xbox_archive) {",
    "      if (platform_hint != LaunchPlatformHint::kXbox360 &&\n"
    "          original_xbox_archive) {",
    "Xbox 360 ZAR route isolation",
)
print("XeniOS now honors Texel's explicit Xbox original/Xbox 360 platform hint; AUTO keeps upstream detection.")

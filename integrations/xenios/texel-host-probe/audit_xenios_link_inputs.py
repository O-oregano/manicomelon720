#!/usr/bin/env python3
"""Fail-fast source audit for duplicate symbols in the Texel/XeniOS link probe."""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[3]
probe = root / "integrations/xenios/texel-host-probe"
host_cmake = (probe / "CMakeLists.txt").read_text()
upstream_cmake = root / "xenios/src/xenia/ui/ios/CMakeLists.txt"
toast_source = root / "xenios/src/xenia/ui/ios/shared/ios_status_toast.mm"

errors = []

if not upstream_cmake.is_file():
    errors.append("Missing upstream xenia-ui-ios CMakeLists.txt.")
else:
    cmake_text = upstream_cmake.read_text()
    if len(re.findall(r"(?m)^\s*shared/ios_status_toast\.mm\s*$", cmake_text)) != 1:
        errors.append("Expected exactly one ios_status_toast.mm source in xenia-ui-ios.")

if not toast_source.is_file():
    errors.append("Missing ios_status_toast.mm implementation.")
else:
    toast_text = toast_source.read_text()
    definitions = re.findall(
        r"(?m)^void\s+xe_ios_show_host_warning\s*\(\s*const\s+std::string\s*&",
        toast_text,
    )
    if len(definitions) != 1:
        errors.append(
            f"Expected exactly one upstream xe_ios_show_host_warning definition; found {len(definitions)}."
        )

# Parse explicit source entries before checking the removed shim. A comment may
# mention the shim as documentation and must not be mistaken for a compiled source.
match = re.search(r"add_library\\(xenia-texel-host SHARED(.*?)\\n\\)", host_cmake, re.S)
if not match:
    errors.append("Could not parse xenia-texel-host source list.")
    entries = []
else:
    entries = []
    for line in match.group(1).splitlines():
        line = line.split("#", 1)[0].strip()
        if line and not line.startswith('"'):
            entries.append(line)
        elif line.startswith('"') and line.endswith('"'):
            entries.append(line.strip('"'))

if any(Path(entry).name == "ios_host_warning_stub.cc" for entry in entries):
    errors.append(
        "ios_host_warning_stub.cc is still compiled into xenia-texel-host; "
        "XeniOS already defines xe_ios_show_host_warning in ios_status_toast.mm."
    )

# Check explicit source entries in the probe target for accidental duplicates.
match = re.search(r"add_library\(xenia-texel-host SHARED(.*?)\n\)", host_cmake, re.S)
if not match:
    errors.append("Could not parse xenia-texel-host source list.")
else:
    entries = []
    for line in match.group(1).splitlines():
        line = line.split("#", 1)[0].strip()
        if line and not line.startswith('"'):
            entries.append(line)
        elif line.startswith('"') and line.endswith('"'):
            entries.append(line.strip('"'))
    duplicates = sorted({entry for entry in entries if entries.count(entry) > 1})
    if duplicates:
        errors.append("Duplicate probe source entries: " + ", ".join(duplicates))

if errors:
    print("XENIOS_LINK_INPUT_AUDIT=FAIL")
    for error in errors:
        print(" - " + error)
    sys.exit(1)

print("XENIOS_LINK_INPUT_AUDIT=PASS")
print(" - host warning shim excluded; upstream toast owns the symbol")
print(" - upstream implementation and CMake registration are unique")
print(" - no duplicate explicit source entries in the host probe")

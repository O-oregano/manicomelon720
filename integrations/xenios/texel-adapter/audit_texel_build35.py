#!/usr/bin/env python3
"""Read-only, repository-wide audit of Texel+ build35 before Xbox/XeniOS changes."""
from pathlib import Path
import os
import re

root = Path(os.environ["TEXEL_ROOT"])
source = root / "Texel"
out = []

def emit(value=""):
    out.append(str(value))

def read_lines(relative):
    path = root / relative
    return path.read_text(errors="replace").splitlines() if path.is_file() else None

def section(relative, ranges=None, full=False, context_before=5, context_after=12):
    lines = read_lines(relative)
    if lines is None:
        emit(f"\n===== MISSING: {relative} =====")
        return
    emit(f"\n===== {relative} ({len(lines)} lines) =====")
    if full:
        emit("\n".join(f"{i+1}: {line}" for i, line in enumerate(lines)))
        return
    spans = []
    if ranges:
        for start, end in ranges:
            spans.append((max(0, start-1), min(len(lines), end)))
    if not spans:
        patterns = re.compile(
            r"GameStart|GamePlayerCover|hasCore|RomIdentifier|sniffDisc|"
            r"launchFile|system\(for:|GameIdentifier|fileURL\(for:|"
            r"replaceLaunchFile|setSystem\(|combineDiscs|discSet|"
            r"SystemFile|GameSystem\.allCases|switch\s+.*(?:system|game\.system)|"
            r"case\s+\.(?:wiiu|nintendoSwitch|gamecube|dreamcast|ps2)"
        )
        matches = [i for i, line in enumerate(lines) if patterns.search(line)]
        for i in matches:
            spans.append((max(0, i-context_before), min(len(lines), i+context_after+1)))
    merged = []
    for lo, hi in sorted(spans):
        if merged and lo <= merged[-1][1] + 2:
            merged[-1] = (merged[-1][0], max(merged[-1][1], hi))
        else:
            merged.append((lo, hi))
    for lo, hi in merged:
        emit("\n".join(f"{j+1}: {lines[j]}" for j in range(lo, hi)))

swift_files = sorted(source.rglob("*.swift"))
game_system_files = []
system_switches = []
system_case_hits = []
all_cases = []
for path in swift_files:
    relative = str(path.relative_to(root))
    lines = path.read_text(errors="replace").splitlines()
    count = sum(line.count("GameSystem") for line in lines)
    if count:
        game_system_files.append((count, relative))
    for index, line in enumerate(lines):
        if re.search(r"\bswitch\s+[^\n]*(?:system|game\.system)", line):
            system_switches.append((relative, index, line.strip()))
        if re.search(r"\bcase\s+\.(?:nes|snes|genesis|gb|gbc|saturn|n64|ps1|gba|ps2|gamecube|nds|psp|wii|n3ds|vita|wiiu|dreamcast|nintendoSwitch)\b", line):
            system_case_hits.append((relative, index, line.strip()))
        if "GameSystem.allCases" in line:
            all_cases.append((relative, index, line.strip()))

emit("TEXEL+ BUILD35 — READ-ONLY XBOX / XENIOS INTEGRATION AUDIT")
emit(f"Source root: {root}")
emit(f"Swift files: {len(swift_files)}")
emit(f"Files referencing GameSystem: {len(game_system_files)}")
emit(f"Literal GameSystem references: {sum(item[0] for item in game_system_files)}")
emit(f"System-dependent switch expressions: {len(system_switches)}")
emit(f"Console case-label hits: {len(system_case_hits)}")
emit(f"GameSystem.allCases call sites: {len(all_cases)}")
emit("\n===== ALL FILES REFERENCING GameSystem =====")
for count, relative in sorted(game_system_files, key=lambda item: (-item[0], item[1])):
    emit(f"{count:3}  {relative}")

emit("\n===== ALL SYSTEM-DEPENDENT SWITCH EXPRESSIONS =====")
for relative, index, line in system_switches:
    lines = read_lines(relative)
    lo, hi = max(0, index-4), min(len(lines), index+17)
    emit(f"\n--- {relative}:{index+1} ---")
    emit("\n".join(f"{i+1}: {lines[i]}" for i in range(lo, hi)))

emit("\n===== ALL GameSystem.allCases CALL SITES =====")
for relative, index, line in all_cases:
    emit(f"{relative}:{index+1}: {line}")

emit("\n===== CORE DATA AND IMPORT PATHS =====")
for relative in [
    "Texel/Models/GameSystem.swift",
    "Texel/Models/Game.swift",
    "Texel/Import/RomIdentifier.swift",
    "Texel/Import/GameImporter.swift",
    "Texel/Models/LibraryStore.swift",
    "Texel/Views/GameLaunch.swift",
    "Texel/Import/GameIdentifier.swift",
    "Texel/Import/CoverArt.swift",
    "Texel/Models/GameCompatibility.swift",
    "Texel/Views/SystemFilesView.swift",
]:
    if relative.endswith(("GameSystem.swift", "Game.swift", "RomIdentifier.swift",
                          "GameCompatibility.swift", "SystemFilesView.swift")):
        section(relative, full=True)
    else:
        section(relative)

emit("\n===== CONTROLLER, SKIN, SAVE, CHEAT AND PER-GAME DEPENDENCIES =====")
for relative in [
    "Texel/Mapping/Models/ConsoleControllerModels.swift",
    "Texel/Mapping/MappingStore.swift",
    "Texel/Mapping/MappingSceneView.swift",
    "Texel/Skins/PadStyle.swift",
    "Texel/Skins/SkinStore.swift",
    "Texel/Skins/ConsoleSkinLayout.swift",
    "Texel/Emulation/GamePreferences.swift",
    "Texel/Emulation/GameSaveFolder.swift",
    "Texel/Emulation/GameSaveFilesView.swift",
    "Texel/Emulation/GameCheats.swift",
    "Texel/Views/GameAddOnsView.swift",
    "Texel/Emulation/TexturePacks.swift",
    "Texel/Emulation/GameLanguage.swift",
    "Texel/Emulation/LinkCable.swift",
    "Texel/Import/BackupPickedFiles.swift",
    "Texel/Import/OtherEmulatorBackup.swift",
    "Texel/Diagnostics/CrashReport.swift",
]:
    section(relative)

emit("\n===== XCODE PROJECT / FRAMEWORK / DEPLOYMENT AUDIT =====")
project = root / "Texel.xcodeproj" / "project.pbxproj"
if project.is_file():
    project_lines = project.read_text(errors="replace").splitlines()
    patterns = re.compile(
        r"IPHONEOS_DEPLOYMENT_TARGET|SWIFT_VERSION|PRODUCT_BUNDLE_IDENTIFIER|"
        r"CODE_SIGN_ENTITLEMENTS|PBXFrameworksBuildPhase|PBXNativeTarget|"
        r"Embed Frameworks|\\.framework|\\.xcframework|CodeSignOnCopy|"
        r"PBXCopyFilesBuildPhase|TARGETED_DEVICE_FAMILY"
    )
    hits = [i for i, line in enumerate(project_lines) if patterns.search(line)]
    spans = []
    for i in hits:
        lo, hi = max(0, i-2), min(len(project_lines), i+4)
        if spans and lo <= spans[-1][1]+1:
            spans[-1] = (spans[-1][0], max(spans[-1][1], hi))
        else:
            spans.append((lo, hi))
    emit(f"project.pbxproj lines: {len(project_lines)}")
    for lo, hi in spans:
        emit("\n".join(f"{i+1}: {project_lines[i]}" for i in range(lo, hi)))
else:
    emit("Texel.xcodeproj/project.pbxproj missing")

entitlements = root / "Texel" / "Texel.entitlements"
if entitlements.is_file():
    emit("\n===== Texel/Texel.entitlements =====")
    emit(entitlements.read_text(errors="replace"))

emit("\n===== AUDIT LIMITS =====")
emit("This report reads source only. It does not change Texel files, build an IPA,")
emit("validate XeniOS runtime behavior, or assume an extension identifies a console.")
emit("ISO/XISO and ZAR must be identified from content signatures/metadata, not extension alone.")

report = "\n".join(out)
print(report[:220000])

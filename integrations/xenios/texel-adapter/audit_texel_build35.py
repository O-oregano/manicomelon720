#!/usr/bin/env python3
from pathlib import Path
import os, re

root = Path(os.environ["TEXEL_ROOT"])
files = [
    "Texel/Models/GameSystem.swift",
    "Texel/Import/RomIdentifier.swift",
    "Texel/Models/Game.swift",
    "Texel/Views/GameLaunch.swift",
    "Texel/Import/CoverArt.swift",
    "Texel/Models/GameCompatibility.swift",
    "Texel/Import/GameIdentifier.swift",
    "Texel/Mapping/Models/ConsoleControllerModels.swift",
    "Texel/Mapping/MappingStore.swift",
    "Texel/Skins/PadStyle.swift",
]
out = []
def emit(s=""): out.append(s)
for rel in files:
    p = root / rel
    if not p.is_file():
        emit(f"\n===== MISSING: {rel} =====")
        continue
    lines = p.read_text(errors="replace").splitlines()
    emit(f"\n===== {rel} ({len(lines)} lines) =====")
    if rel.endswith("GameSystem.swift") or rel.endswith("RomIdentifier.swift") or rel.endswith("ConsoleControllerModels.swift"):
        emit("\n".join(f"{i+1}: {line}" for i,line in enumerate(lines)))
    elif rel.endswith("Game.swift"):
        for i,line in enumerate(lines):
            if re.search(r"\b(struct Game|enum CodingKeys|init\(|var |let |case )", line):
                lo=max(0,i-2); hi=min(len(lines),i+3)
                emit("\n".join(f"{j+1}: {lines[j]}" for j in range(lo,hi)))
    else:
        matches = []
        for i,line in enumerate(lines):
            if re.search(r"switch\s+.*(system|game\.system)|case\s+\.wiiu|case\s+\.nintendoSwitch|case\s+\.gamecube|case\s+\.dreamcast|GameStart|GamePlayerCover|sniffDisc|default:\s*\.ps2", line):
                matches.append(i)
        spans=[]
        for i in matches:
            lo=max(0,i-5); hi=min(len(lines),i+9)
            if spans and lo <= spans[-1][1]+2: spans[-1]=(spans[-1][0],max(spans[-1][1],hi))
            else: spans.append((lo,hi))
        for lo,hi in spans:
            emit("\n".join(f"{j+1}: {lines[j]}" for j in range(lo,hi)))
report="\n".join(out)
print(report[:90000])

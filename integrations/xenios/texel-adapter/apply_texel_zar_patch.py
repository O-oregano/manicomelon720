#!/usr/bin/env python3
"""Apply the isolated Xbox 360 / ZAR integration to the pinned Texel checkout."""
from pathlib import Path
import os

root = Path(os.environ["TEXEL_ROOT"])

def replace_once(relative, old, new):
    path = root / relative
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise SystemExit(f"{relative}: expected one patch anchor, found {count}: {old!r}")
    path.write_text(source.replace(old, new))
    print(f"Patched {relative}")

replace_once(
    "Texel/Models/GameSystem.swift",
    "case nes, snes, genesis, gb, gbc, saturn, n64, ps1, gba, ps2, gamecube, nds, psp, wii, n3ds, vita, wiiu, dreamcast, nintendoSwitch",
    "case nes, snes, genesis, gb, gbc, saturn, n64, ps1, gba, ps2, gamecube, nds, psp, wii, n3ds, vita, wiiu, dreamcast, nintendoSwitch, xbox360"
)
replace_once(
    "Texel/Models/GameSystem.swift",
    '        case .nintendoSwitch: "Nintendo Switch"\n',
    '        case .nintendoSwitch: "Nintendo Switch"\n        case .xbox360: "Xbox 360"\n'
)
replace_once(
    "Texel/Models/GameSystem.swift",
    '        case .nintendoSwitch: "SWITCH"\n',
    '        case .nintendoSwitch: "SWITCH"\n        case .xbox360: "X360"\n'
)
replace_once(
    "Texel/Models/GameSystem.swift",
    "case .nes, .genesis, .saturn, .ps2, .gamecube, .wii, .vita, .wiiu: 0.71",
    "case .nes, .genesis, .saturn, .ps2, .gamecube, .wii, .vita, .wiiu, .xbox360: 0.71"
)
replace_once(
    "Texel/Models/GameSystem.swift",
    "var supportsSaveStates: Bool { self != .wiiu && self != .vita && self != .nintendoSwitch }",
    "var supportsSaveStates: Bool { self != .wiiu && self != .vita && self != .nintendoSwitch && self != .xbox360 }"
)
replace_once(
    "Texel/Import/RomIdentifier.swift",
    '"rvz", "wia", "wud", "wux", "wua", "rpx", "iso",',
    '"rvz", "wia", "wud", "wux", "wua", "rpx", "zar", "iso",'
)
replace_once(
    "Texel/Import/RomIdentifier.swift",
    '        case "wud", "wux", "wua", "rpx", "tmd": return .wiiu\n',
    '        case "zar": return .xbox360\n        case "wud", "wux", "wua", "rpx", "tmd": return .wiiu\n'
)
replace_once(
    "Texel/Views/GameLaunch.swift",
    "            || (system == .nintendoSwitch && SwitchCore.isInstalled)",
    "            || (system == .nintendoSwitch && SwitchCore.isInstalled)\n            || (system == .xbox360 && XeniOSFrameworkAvailability.isInstalled)"
)
replace_once(
    "Texel/Views/GameLaunch.swift",
    "                } else if game.system == .wiiu {\n                    WiiUPlayerView(game: game)\n",
    "                } else if game.system == .wiiu {\n                    WiiUPlayerView(game: game)\n                } else if game.system == .xbox360 {\n                    XeniOSPlayerView(game: game)\n"
)
print("Xbox 360 ZAR source patch completed.")

# Diagnostic rebuild trigger: inspect exhaustive GameSystem switches in the pinned Texel checkout.

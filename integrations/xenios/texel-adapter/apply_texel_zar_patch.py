#!/usr/bin/env python3
"""Apply the isolated Xbox original and Xbox 360 integrations to the pinned Texel checkout."""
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
    "case nes, snes, genesis, gb, gbc, saturn, n64, ps1, gba, ps2, gamecube, nds, psp, wii, n3ds, vita, wiiu, dreamcast, nintendoSwitch, xbox, xbox360"
)
replace_once(
    "Texel/Models/GameSystem.swift",
    '        case .nintendoSwitch: "Nintendo Switch"\n',
    '        case .nintendoSwitch: "Nintendo Switch"\n        case .xbox: "Xbox"\n        case .xbox360: "Xbox 360"\n'
)
replace_once(
    "Texel/Models/GameSystem.swift",
    '        case .nintendoSwitch: "SWITCH"\n',
    '        case .nintendoSwitch: "SWITCH"\n        case .xbox: "XBOX"\n        case .xbox360: "X360"\n'
)
replace_once(
    "Texel/Models/GameSystem.swift",
    "case .nes, .genesis, .saturn, .ps2, .gamecube, .wii, .vita, .wiiu: 0.71",
    "case .nes, .genesis, .saturn, .ps2, .gamecube, .wii, .vita, .wiiu, .xbox, .xbox360: 0.71"
)
replace_once(
    "Texel/Models/GameSystem.swift",
    "var supportsSaveStates: Bool { self != .wiiu && self != .vita && self != .nintendoSwitch }",
    "var supportsSaveStates: Bool { self != .wiiu && self != .vita && self != .nintendoSwitch && self != .xbox && self != .xbox360 }"
)
replace_once(
    "Texel/Import/RomIdentifier.swift",
    '"rvz", "wia", "wud", "wux", "wua", "rpx", "iso",',
    '"rvz", "wia", "wud", "wux", "wua", "rpx", "zar", "xbe", "iso",'
)
replace_once(
    "Texel/Import/RomIdentifier.swift",
    '        case "wud", "wux", "wua", "rpx", "tmd": return .wiiu\n',
    '        case "zar": return .xbox360\n        case "xbe": return .xbox\n        case "wud", "wux", "wua", "rpx", "tmd": return .wiiu\n'
)
replace_once(
    "Texel/Mapping/Models/ConsoleControllerModels.swift",
    "        case .ps1, .ps2: return PlayStationModels.dualShock(grey: system == .ps1)\n",
    "        case .xbox, .xbox360: return SwitchPadModels.proStyle()\n        case .ps1, .ps2: return PlayStationModels.dualShock(grey: system == .ps1)\n"
)

replace_once(
    "Texel/Views/GameLaunch.swift",
    "            || (system == .nintendoSwitch && SwitchCore.isInstalled)",
    "            || (system == .nintendoSwitch && SwitchCore.isInstalled)\n            || (system == .xbox && XeniOSFrameworkAvailability.isInstalled)\n            || (system == .xbox360 && XeniOSFrameworkAvailability.isInstalled)"
)
replace_once(
    "Texel/Views/GameLaunch.swift",
    "                } else if game.system == .wiiu {\n                    WiiUPlayerView(game: game)\n",
    "                } else if game.system == .wiiu {\n                    WiiUPlayerView(game: game)\n                } else if game.system == .xbox || game.system == .xbox360 {\n                    XeniOSPlayerView(game: game, onExit: { playing = nil })\n"
)

replace_once(
    "Texel/Views/SystemFilesView.swift",
    "            ForEach(leftSystems, id: \\.self) { section($0) }",
    "            Section {\n                NavigationLink { XeniOSXeFuSettingsView() } label: {\n                    Label(\"Xbox original · XeFu\", systemImage: \"externaldrive\")\n                }\n            } header: { Text(\"Xbox original\") }\n            ForEach(leftSystems, id: \\.self) { section($0) }"
)
print("Xbox original and Xbox 360 source patch completed.")

# Diagnostic rebuild trigger: inspect exhaustive GameSystem switches in the pinned Texel checkout.

# Keep Xbox 360 out of Libretro metadata databases; XeniOS owns its identity and input.
replace_once(
    "Texel/Import/CoverArt.swift",
    '        case .wiiu: "Nintendo_-_Wii_U"\n',
    '        case .wiiu: "Nintendo_-_Wii_U"\n        case .xbox: "Microsoft_-_Xbox"\n        case .xbox360: "Microsoft_-_Xbox_360"\n'
)
replace_once(
    "Texel/Models/GameCompatibility.swift",
    "        case .wiiu:\n            return []",
    "        case .wiiu, .xbox, .xbox360:\n            return []"
)
replace_once(
    "Texel/Import/GameIdentifier.swift",
    "        case .wiiu, .n3ds, .vita, .nintendoSwitch: nil",
    "        case .wiiu, .n3ds, .vita, .nintendoSwitch, .xbox, .xbox360: nil"
)
replace_once(
    "Texel/Mapping/MappingStore.swift",
    "        case .wiiu, .nintendoSwitch:",
    "        case .xbox, .xbox360:\n            [(.a, \"A\"), (.b, \"B\"), (.x, \"X\"), (.y, \"Y\"), (.l, \"LB\"), (.r, \"RB\"), (.l2, \"LT\"), (.r2, \"RT\"),\n             (.l3, \"Left stick button\"), (.r3, \"Right stick button\"), (.select, \"View\"), (.start, \"Menu\")]\n        case .wiiu, .nintendoSwitch:"
)
# Add a neutral dark Xbox-style controller skin without changing other consoles.
replace_once(
    "Texel/Skins/PadStyle.swift",
    "        case .nintendoSwitch:\n            // Grey Joy-Con:",
    "        case .xbox, .xbox360:\n            return make(shell: [0x292B30, 0x111318], corner: 52, dpad: 0x202228, face: 0x202228, faceText: 0xE8E9EC, key: 0x34363D, keyText: 0xE8E9EC, label: 0xC8CAD0, stick: 0x181A1F)\n        case .nintendoSwitch:\n            // Grey Joy-Con:"
)
replace_once(
    "Texel/Skins/PadStyle.swift",
    '        case .nintendoSwitch: "Gray"\n',
    '        case .nintendoSwitch: "Gray"\n        case .xbox: "Carbon Black"\n        case .xbox360: "Carbon Black"\n'
)
replace_once(
    "Texel/Skins/PadStyle.swift",
    "        switch system {\n        case .nes, .gb, .gbc:",
    "        switch system {\n        case .xbox, .xbox360:\n            return PadSpec(\n                faces: diamond(top: (\"Y\", .x), right: (\"B\", .a), bottom: (\"A\", .b), left: (\"X\", .y)),\n                leftShoulders: [Key(label: \"LB\", pad: .l)], rightShoulders: [Key(label: \"RB\", pad: .r)],\n                keys: [Key(label: \"View\", pad: .select), Key(label: \"Menu\", pad: .start)], leftStick: true, rightStick: true)\n        case .nes, .gb, .gbc:"
)

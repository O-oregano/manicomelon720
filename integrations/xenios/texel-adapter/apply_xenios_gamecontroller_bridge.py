#!/usr/bin/env python3
from pathlib import Path

root = Path("xenios")
touch_dir = root / "src/xenia/hid/touch"
touch_dir.mkdir(parents=True, exist_ok=True)
for name in ("ios_gamecontroller_input_driver_ios.mm", "ios_gamecontroller_input_driver_ios.h"):
    source = Path("integrations/xenios/texel-host-probe") / name
    target = touch_dir / name
    target.write_text(source.read_text())

touch_path = touch_dir / "touch_hid_ios.cc"
source = touch_path.read_text()
if '#include <utility>' not in source:
    source = source.replace('#include "xenia/hid/touch/touch_hid_ios.h"', '#include "xenia/hid/touch/touch_hid_ios.h"\n\n#include <utility>', 1)
replacements = [
    ('#include "xenia/hid/sdl/sdl_hid.h"',
     '#include "xenia/hid/sdl/sdl_hid.h"\n#include "xenia/hid/touch/ios_gamecontroller_input_driver_ios.h"'),
    ('physical_(sdl::Create(window, z_order)) {}',
     'physical_(sdl::Create(window, z_order)),\n        game_controller_(ios_gamecontroller::Create(window, z_order)) {}'),
    ('    const X_STATUS touch_result = touch_->Setup();',
     '    const X_STATUS touch_result = touch_->Setup();\n'
     '    if (game_controller_ && XFAILED(game_controller_->Setup())) {\n'
     '      TexelIOSWindowDiagnosticCString("ios_gamecontroller_setup_failed", "GCController input driver Setup failed");\n'
     '      game_controller_.reset();\n'
     '    }\n'
     '    if (game_controller_) {\n'
     '      game_controller_->set_devices_changed_callback([this]() { NotifyDevicesChanged(); });\n'
     '      TexelIOSWindowDiagnosticCString("ios_gamecontroller_setup_ok", "GCController input driver Setup succeeded");\n'
     '    }'),
    ('    if (devices.empty()) {\n      devices = touch_->EnumerateDevices();',
     '    if (game_controller_) {\n'
     '      auto ios_devices = game_controller_->EnumerateDevices();\n'
     '      const std::string detail = "gamecontroller_devices=" + std::to_string(ios_devices.size());\n'
     '      TexelIOSWindowDiagnosticCString("ios_gamecontroller_enumeration", detail.c_str());\n'
     '      for (auto& device : ios_devices) {\n'
     '        device.driver_slot = uint8_t(device.driver_slot + kGameControllerSlotBase);\n'
     '        devices.push_back(std::move(device));\n'
     '      }\n'
     '    }\n'
     '    if (devices.empty()) {\n      devices = touch_->EnumerateDevices();'),
    ('    return slot == kTouchSlot\n'
     '               ? touch_->GetCapabilities(0, flags, caps)\n'
     '               : (physical_ ? physical_->GetCapabilities(slot, flags, caps)\n'
     '                            : X_ERROR_DEVICE_NOT_CONNECTED);',
     '    if (slot == kTouchSlot) return touch_->GetCapabilities(0, flags, caps);\n'
     '    if (slot >= kGameControllerSlotBase) return game_controller_ ? game_controller_->GetCapabilities(slot - kGameControllerSlotBase, flags, caps) : X_ERROR_DEVICE_NOT_CONNECTED;\n'
     '    return physical_ ? physical_->GetCapabilities(slot, flags, caps) : X_ERROR_DEVICE_NOT_CONNECTED;'),
    ('    return slot == kTouchSlot ? touch_->GetState(0, state)\n'
     '                              : (physical_ ? physical_->GetState(slot, state)\n'
     '                                           : X_ERROR_DEVICE_NOT_CONNECTED);',
     '    if (slot == kTouchSlot) return touch_->GetState(0, state);\n'
     '    if (slot >= kGameControllerSlotBase) return game_controller_ ? game_controller_->GetState(slot - kGameControllerSlotBase, state) : X_ERROR_DEVICE_NOT_CONNECTED;\n'
     '    return physical_ ? physical_->GetState(slot, state) : X_ERROR_DEVICE_NOT_CONNECTED;'),
    ('    return slot == kTouchSlot\n'
     '               ? touch_->SetState(0, vibration)\n'
     '               : (physical_ ? physical_->SetState(slot, vibration)\n'
     '                            : X_ERROR_DEVICE_NOT_CONNECTED);',
     '    if (slot == kTouchSlot) return touch_->SetState(0, vibration);\n'
     '    if (slot >= kGameControllerSlotBase) return game_controller_ ? game_controller_->SetState(slot - kGameControllerSlotBase, vibration) : X_ERROR_DEVICE_NOT_CONNECTED;\n'
     '    return physical_ ? physical_->SetState(slot, vibration) : X_ERROR_DEVICE_NOT_CONNECTED;'),
    ('    return slot == kTouchSlot\n'
     '               ? touch_->GetKeystroke(0, flags, key)\n'
     '               : (physical_ ? physical_->GetKeystroke(slot, flags, key)\n'
     '                            : X_ERROR_DEVICE_NOT_CONNECTED);',
     '    if (slot == kTouchSlot) return touch_->GetKeystroke(0, flags, key);\n'
     '    if (slot >= kGameControllerSlotBase) return game_controller_ ? game_controller_->GetKeystroke(slot - kGameControllerSlotBase, flags, key) : X_ERROR_DEVICE_NOT_CONNECTED;\n'
     '    return physical_ ? physical_->GetKeystroke(slot, flags, key) : X_ERROR_DEVICE_NOT_CONNECTED;'),
    ('    if (slot != kTouchSlot && physical_) {\n'
     '      physical_->OnBoundToSlot(slot, guest_slot);\n'
     '    }',
     '    if (slot == kTouchSlot) return;\n'
     '    if (slot >= kGameControllerSlotBase) { if (game_controller_) game_controller_->OnBoundToSlot(slot - kGameControllerSlotBase, guest_slot); }\n'
     '    else if (physical_) physical_->OnBoundToSlot(slot, guest_slot);'),
    ('    if (slot != kTouchSlot && physical_) {\n'
     '      physical_->OnUnboundFromSlot(slot);\n'
     '    }',
     '    if (slot == kTouchSlot) return;\n'
     '    if (slot >= kGameControllerSlotBase) { if (game_controller_) game_controller_->OnUnboundFromSlot(slot - kGameControllerSlotBase); }\n'
     '    else if (physical_) physical_->OnUnboundFromSlot(slot);'),
    ('    if (physical_) {\n      physical_->ResetKeystrokes();\n    }\n'
     '  }\n\n private:\n  static constexpr uint8_t kTouchSlot = 0xFF;\n'
     '  std::unique_ptr<InputDriver> touch_;\n'
     '  std::unique_ptr<InputDriver> physical_;',
     '    if (physical_) physical_->ResetKeystrokes();\n'
     '    if (game_controller_) game_controller_->ResetKeystrokes();\n'
     '  }\n\n private:\n  static constexpr uint8_t kTouchSlot = 0xFF;\n'
     '  static constexpr uint8_t kGameControllerSlotBase = 0x80;\n'
     '  std::unique_ptr<InputDriver> touch_;\n'
     '  std::unique_ptr<InputDriver> physical_;\n'
     '  std::unique_ptr<InputDriver> game_controller_;'),
]
for old, new in replacements:
    if source.count(old) != 1:
        raise SystemExit(f"Expected exactly one source pattern, found {source.count(old)}: {old[:90]!r}")
    source = source.replace(old, new, 1)
discard_old = """  void DiscardKeystrokes() override {
    if (physical_) {
      physical_->DiscardKeystrokes();
    }
  }"""
discard_new = """  void DiscardKeystrokes() override {
    if (physical_) physical_->DiscardKeystrokes();
    if (game_controller_) game_controller_->DiscardKeystrokes();
  }"""
if "void DiscardKeystrokes() override" in source:
    if source.count(discard_old) != 1:
        raise SystemExit("Expected upstream DiscardKeystrokes implementation exactly once")
    source = source.replace(discard_old, discard_new, 1)
else:
    reset_anchor = "  void ResetKeystrokes() override {"
    if source.count(reset_anchor) != 1:
        raise SystemExit("Could not locate ResetKeystrokes to add composite discard forwarding")
    source = source.replace(reset_anchor, discard_new + "\\n" + reset_anchor, 1)

touch_path.write_text(source)

cmake_path = touch_dir / "CMakeLists.txt"
cmake = cmake_path.read_text()
old = "    touch_input_driver_ios.cc\n    touch_input_driver_ios.h"
if cmake.count(old) != 1:
    raise SystemExit("Expected iOS touch driver source list exactly once")
cmake_path.write_text(cmake.replace(
    old, old + "\n    ios_gamecontroller_input_driver_ios.mm\n    ios_gamecontroller_input_driver_ios.h", 1
))
print("Installed GCController-to-XInput driver and composed it with SDL + touch fallback.")

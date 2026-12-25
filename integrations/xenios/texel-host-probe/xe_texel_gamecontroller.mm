#import <GameController/GameController.h>
#import <Foundation/Foundation.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

#include "xenia/hid/input_driver.h"
#include "xenia/base/logging.h"

namespace xe {
namespace hid {
namespace texel {

namespace {
constexpr uint8_t kAppleSlotBase = 0x80;
constexpr uint8_t kAppleSlotLimit = 0x84;

int16_t AxisToXInput(float value) {
  const float clamped = std::max(-1.0f, std::min(1.0f, value));
  const float scaled = clamped < 0.0f ? clamped * 32768.0f : clamped * 32767.0f;
  return static_cast<int16_t>(std::lround(scaled));
}

uint8_t TriggerToXInput(float value) {
  const float clamped = std::max(0.0f, std::min(1.0f, value));
  return static_cast<uint8_t>(std::lround(clamped * 255.0f));
}

bool Pressed(GCControllerButtonInput* button) {
  return button && button.isPressed;
}

void SetButton(uint16_t* buttons, bool pressed, uint16_t mask) {
  if (pressed) *buttons |= mask;
}

// Append native input events to the same file exported by Texel's Swift UI.
void AppendNativeDiagnostic(const std::string& message) {
  @autoreleasepool {
    NSArray<NSString*>* paths = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES);
    NSString* directory = paths.firstObject;
    if (!directory) return;
    NSString* path = [directory stringByAppendingPathComponent:
        @"XeniOS-video-diagnostics.log"];
    NSString* message_string = [NSString stringWithUTF8String:message.c_str()];
    if (!message_string) return;
    NSString* line = [message_string stringByAppendingString:@"\n"];
    NSData* data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return;
    static std::mutex file_mutex;
    std::lock_guard<std::mutex> lock(file_mutex);
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
      [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    }
    NSFileHandle* handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) return;
    [handle seekToEndOfFile];
    [handle writeData:data];
    [handle closeFile];
  }
}

}  // namespace

class AppleGameControllerInputDriver final : public InputDriver {
 public:
  AppleGameControllerInputDriver(ui::Window* window, size_t z_order)
      : InputDriver(window, z_order) {}

  ~AppleGameControllerInputDriver() override {
    if (connect_token_) {
      [[NSNotificationCenter defaultCenter] removeObserver:connect_token_];
      [connect_token_ release];
      connect_token_ = nil;
    }
    if (disconnect_token_) {
      [[NSNotificationCenter defaultCenter] removeObserver:disconnect_token_];
      [disconnect_token_ release];
      disconnect_token_ = nil;
    }
    [controllers_ release];
    controllers_ = nil;
  }

  X_STATUS Setup() override {
    auto install = ^{
      [controllers_ release];
      controllers_ = [[NSMutableArray alloc] initWithArray:[GCController controllers]];
      NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
      connect_token_ = [[center
          addObserverForName:GCControllerDidConnectNotification
                      object:nil
                       queue:[NSOperationQueue mainQueue]
                  usingBlock:^(NSNotification* note) {
                    GCController* controller = (GCController*)note.object;
                    if (!controller) return;
                    {
                      std::lock_guard<std::mutex> lock(mutex_);
                      if (![controllers_ containsObject:controller]) {
                        [controllers_ addObject:controller];
                      }
                    }
                    const std::string name = controller.vendorName.UTF8String
                        ? controller.vendorName.UTF8String : "unknown";
                    XELOGI("Apple GameController connected: {}", name);
                    AppendNativeDiagnostic("native_gamecontroller_connected name=" + name);
                    NotifyDevicesChanged();
                  }] retain];
      disconnect_token_ = [[center
          addObserverForName:GCControllerDidDisconnectNotification
                      object:nil
                       queue:[NSOperationQueue mainQueue]
                  usingBlock:^(NSNotification* note) {
                    GCController* controller = (GCController*)note.object;
                    if (!controller) return;
                    {
                      std::lock_guard<std::mutex> lock(mutex_);
                      [controllers_ removeObject:controller];
                    }
                    const std::string name = controller.vendorName.UTF8String
                        ? controller.vendorName.UTF8String : "unknown";
                    XELOGI("Apple GameController disconnected: {}", name);
                    AppendNativeDiagnostic("native_gamecontroller_disconnected name=" + name);
                    NotifyDevicesChanged();
                  }] retain];
    };

    if ([NSThread isMainThread]) {
      install();
    } else {
      dispatch_sync(dispatch_get_main_queue(), install);
    }
    XELOGI("Apple GameController driver ready; devices={}",
           static_cast<unsigned long>(controllers_.count));
    AppendNativeDiagnostic("native_gamecontroller_driver_ready count=" +
                           std::to_string(controllers_.count));
    return X_STATUS_SUCCESS;
  }

  InputType GetInputType() const override { return InputType::Controller; }

  std::vector<InputDeviceInfo> EnumerateDevices() override {
    std::vector<InputDeviceInfo> devices;
    std::lock_guard<std::mutex> lock(mutex_);
    const NSUInteger count = std::min<NSUInteger>(controllers_.count, 4);
    devices.reserve(count);
    for (NSUInteger i = 0; i < count; ++i) {
      GCController* controller = [controllers_ objectAtIndex:i];
      const std::string name = controller.vendorName.UTF8String
                                   ? controller.vendorName.UTF8String
                                   : "Apple GameController";
      InputDeviceInfo info{};
      info.driver_slot = static_cast<uint8_t>(kAppleSlotBase + i);
      info.stable_id = "apple-gamecontroller:" + name + ":" +
                       std::to_string(static_cast<unsigned long long>(controller.hash));
      info.display_name = name;
      info.subtype = XINPUT_DEVSUBTYPE_GAMEPAD;
      info.preferred_slot = i == 0 ? 0 : -1;
      info.auto_bind = true;
      devices.push_back(std::move(info));
    }
    return devices;
  }

  X_RESULT GetCapabilities(uint32_t slot, uint32_t flags,
                           X_INPUT_CAPABILITIES* caps) override {
    if (!caps) return X_ERROR_INVALID_PARAMETER;
    GCController* controller = ControllerForSlot(slot);
    if (!controller) return X_ERROR_DEVICE_NOT_CONNECTED;
    [controller release];
    *caps = {};
    caps->type = XINPUT_DEVTYPE_GAMEPAD;
    caps->sub_type = XINPUT_DEVSUBTYPE_GAMEPAD;
    return X_ERROR_SUCCESS;
  }

  X_RESULT GetState(uint32_t slot, X_INPUT_STATE* out_state) override {
    if (!out_state) return X_ERROR_INVALID_PARAMETER;
    GCController* controller = ControllerForSlot(slot);
    if (!controller) return X_ERROR_DEVICE_NOT_CONNECTED;

    X_INPUT_STATE state{};
    state.packet_number = ++packet_number_;
    uint16_t buttons = 0;

    GCExtendedGamepad* extended = controller.extendedGamepad;
    GCGamepad* standard = controller.gamepad;
    GCMicroGamepad* micro = controller.microGamepad;

    if (extended) {
      SetButton(&buttons, Pressed(extended.buttonA), X_INPUT_GAMEPAD_A);
      SetButton(&buttons, Pressed(extended.buttonB), X_INPUT_GAMEPAD_B);
      SetButton(&buttons, Pressed(extended.buttonX), X_INPUT_GAMEPAD_X);
      SetButton(&buttons, Pressed(extended.buttonY), X_INPUT_GAMEPAD_Y);
      SetButton(&buttons, Pressed(extended.dpad.up), X_INPUT_GAMEPAD_DPAD_UP);
      SetButton(&buttons, Pressed(extended.dpad.down), X_INPUT_GAMEPAD_DPAD_DOWN);
      SetButton(&buttons, Pressed(extended.dpad.left), X_INPUT_GAMEPAD_DPAD_LEFT);
      SetButton(&buttons, Pressed(extended.dpad.right), X_INPUT_GAMEPAD_DPAD_RIGHT);
      SetButton(&buttons, Pressed(extended.buttonMenu), X_INPUT_GAMEPAD_START);
      SetButton(&buttons, Pressed(extended.buttonOptions), X_INPUT_GAMEPAD_BACK);
      SetButton(&buttons, Pressed(extended.leftShoulder), X_INPUT_GAMEPAD_LEFT_SHOULDER);
      SetButton(&buttons, Pressed(extended.rightShoulder), X_INPUT_GAMEPAD_RIGHT_SHOULDER);
      state.gamepad.left_trigger = TriggerToXInput(extended.leftTrigger.value);
      state.gamepad.right_trigger = TriggerToXInput(extended.rightTrigger.value);
      state.gamepad.thumb_lx = AxisToXInput(extended.leftThumbstick.xAxis.value);
      state.gamepad.thumb_ly = AxisToXInput(extended.leftThumbstick.yAxis.value);
      state.gamepad.thumb_rx = AxisToXInput(extended.rightThumbstick.xAxis.value);
      state.gamepad.thumb_ry = AxisToXInput(extended.rightThumbstick.yAxis.value);
      SetButton(&buttons, Pressed(extended.leftThumbstickButton), X_INPUT_GAMEPAD_LEFT_THUMB);
      SetButton(&buttons, Pressed(extended.rightThumbstickButton), X_INPUT_GAMEPAD_RIGHT_THUMB);
    } else if (standard) {
      SetButton(&buttons, Pressed(standard.buttonA), X_INPUT_GAMEPAD_A);
      SetButton(&buttons, Pressed(standard.buttonB), X_INPUT_GAMEPAD_B);
      SetButton(&buttons, Pressed(standard.buttonX), X_INPUT_GAMEPAD_X);
      SetButton(&buttons, Pressed(standard.buttonY), X_INPUT_GAMEPAD_Y);
      SetButton(&buttons, Pressed(standard.dpad.up), X_INPUT_GAMEPAD_DPAD_UP);
      SetButton(&buttons, Pressed(standard.dpad.down), X_INPUT_GAMEPAD_DPAD_DOWN);
      SetButton(&buttons, Pressed(standard.dpad.left), X_INPUT_GAMEPAD_DPAD_LEFT);
      SetButton(&buttons, Pressed(standard.dpad.right), X_INPUT_GAMEPAD_DPAD_RIGHT);
    } else if (micro) {
      SetButton(&buttons, Pressed(micro.buttonA), X_INPUT_GAMEPAD_A);
      SetButton(&buttons, Pressed(micro.buttonX), X_INPUT_GAMEPAD_B);
      SetButton(&buttons, Pressed(micro.dpad.up), X_INPUT_GAMEPAD_DPAD_UP);
      SetButton(&buttons, Pressed(micro.dpad.down), X_INPUT_GAMEPAD_DPAD_DOWN);
      SetButton(&buttons, Pressed(micro.dpad.left), X_INPUT_GAMEPAD_DPAD_LEFT);
      SetButton(&buttons, Pressed(micro.dpad.right), X_INPUT_GAMEPAD_DPAD_RIGHT);
    } else {
      [controller release];
      return X_ERROR_DEVICE_NOT_CONNECTED;
    }

    state.gamepad.buttons = buttons;
    *out_state = state;
    if (buttons != 0 || state.gamepad.left_trigger != 0 ||
        state.gamepad.right_trigger != 0 || state.gamepad.thumb_lx != 0 ||
        state.gamepad.thumb_ly != 0 || state.gamepad.thumb_rx != 0 ||
        state.gamepad.thumb_ry != 0) {
      const uint64_t sample = ++active_samples_;
      if (sample == 1 || (sample % 120) == 0) {
        const std::string detail =
            "native_xinput_state slot=" + std::to_string(slot) +
            " buttons=" + std::to_string(buttons) +
            " lx=" + std::to_string(static_cast<int>(state.gamepad.thumb_lx)) +
            " ly=" + std::to_string(static_cast<int>(state.gamepad.thumb_ly)) +
            " rx=" + std::to_string(static_cast<int>(state.gamepad.thumb_rx)) +
            " ry=" + std::to_string(static_cast<int>(state.gamepad.thumb_ry)) +
            " lt=" + std::to_string(state.gamepad.left_trigger) +
            " rt=" + std::to_string(state.gamepad.right_trigger);
        XELOGI("{}", detail);
        AppendNativeDiagnostic(detail);
      }
    }
    [controller release];
    return X_ERROR_SUCCESS;
  }

  X_RESULT SetState(uint32_t slot, X_INPUT_VIBRATION* vibration) override {
    GCController* controller = ControllerForSlot(slot);
    if (!controller) return X_ERROR_DEVICE_NOT_CONNECTED;
    [controller release];
    return X_ERROR_SUCCESS;
  }

  X_RESULT GetKeystroke(uint32_t slot, uint32_t flags,
                        X_INPUT_KEYSTROKE* key) override {
    if (!key) return X_ERROR_INVALID_PARAMETER;
    GCController* controller = ControllerForSlot(slot);
    if (!controller) return X_ERROR_DEVICE_NOT_CONNECTED;
    [controller release];
    return X_ERROR_EMPTY;
  }

 private:
  GCController* ControllerForSlot(uint32_t slot) {
    if (slot < kAppleSlotBase || slot >= kAppleSlotLimit) return nil;
    GCController* result = nil;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      const NSUInteger index = slot - kAppleSlotBase;
      if (index < controllers_.count) {
        result = [[controllers_ objectAtIndex:index] retain];
      }
    }
    return result;
  }

  NSMutableArray* controllers_ = nil;
  id connect_token_ = nil;
  id disconnect_token_ = nil;
  std::mutex mutex_;
  std::atomic<uint32_t> packet_number_{0};
  std::atomic<uint64_t> active_samples_{0};
};

std::unique_ptr<InputDriver> CreateAppleGameControllerDriver(
    ui::Window* window, size_t z_order) {
  return std::make_unique<AppleGameControllerInputDriver>(window, z_order);
}

}  // namespace texel
}  // namespace hid
}  // namespace xe

/**
 * iOS GameController input driver for XeniOS.
 * Converts the GameController profile into XInput so controllers discovered by
 * iOS (Bluetooth or USB) are visible even when SDL's iOS HID backend misses them.
 */
#import <Foundation/Foundation.h>
#import <GameController/GameController.h>
#import <UIKit/UIKit.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include "xenia/hid/input_driver.h"

namespace xe {
namespace hid {
namespace ios_gamecontroller {

namespace {
constexpr size_t kMaximumControllers = 4;

int16_t AxisValue(float value) {
  const float clamped = std::max(-1.0f, std::min(1.0f, value));
  return static_cast<int16_t>(std::lround(clamped * 32767.0f));
}

uint8_t TriggerValue(float value) {
  const float clamped = std::max(0.0f, std::min(1.0f, value));
  return static_cast<uint8_t>(std::lround(clamped * 255.0f));
}

NSString* ControllerName(GCController* controller) {
  NSString* name = controller.vendorName;
  if (!name.length && controller.extendedGamepad) name = @"Game Controller";
  return name.length ? name : @"iOS Game Controller";
}
}  // namespace

class IOSGameControllerInputDriver final : public InputDriver {
 public:
  IOSGameControllerInputDriver(ui::Window* window, size_t window_z_order)
      : InputDriver(window, window_z_order) {}

  ~IOSGameControllerInputDriver() override {
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    if (connect_observer_) {
      [center removeObserver:connect_observer_];
      [connect_observer_ release];
      connect_observer_ = nil;
    }
    if (disconnect_observer_) {
      [center removeObserver:disconnect_observer_];
      [disconnect_observer_ release];
      disconnect_observer_ = nil;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    for (GCController*& controller : controllers_) {
      [controller release];
      controller = nil;
    }
  }

  X_STATUS Setup() override {
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    connect_observer_ = [[center
        addObserverForName:GCControllerDidConnectNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification* note) {
                  this->OnConnected((GCController*)note.object);
                }] retain];
    disconnect_observer_ = [[center
        addObserverForName:GCControllerDidDisconnectNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification* note) {
                  this->OnDisconnected((GCController*)note.object);
                }] retain];

    void (^enumerate_existing)(void) = ^{
      for (GCController* controller in [GCController controllers]) {
        this->OnConnected(controller);
      }
    };
    if ([NSThread isMainThread]) {
      enumerate_existing();
    } else {
      dispatch_sync(dispatch_get_main_queue(), enumerate_existing);
    }
    return X_STATUS_SUCCESS;
  }

  InputType GetInputType() const override { return InputType::Controller; }

  std::vector<InputDeviceInfo> EnumerateDevices() override {
    std::vector<InputDeviceInfo> devices;
    std::lock_guard<std::mutex> lock(mutex_);
    for (uint8_t slot = 0; slot < controllers_.size(); ++slot) {
      GCController* controller = controllers_[slot];
      if (!controller || (!controller.extendedGamepad && !controller.microGamepad)) {
        continue;
      }
      InputDeviceInfo info = {};
      info.driver_slot = slot;
      NSString* vendor = ControllerName(controller);
      const char* utf8 = vendor.UTF8String;
      info.stable_id = std::string("ios-gamecontroller:") +
                       (utf8 ? utf8 : "controller") + ":" +
                       std::to_string(slot);
      info.display_name = utf8 ? utf8 : "iOS Game Controller";
      info.subtype = XINPUT_DEVSUBTYPE_GAMEPAD;
      info.preferred_slot = slot == 0 ? 0 : -1;
      info.auto_bind = true;
      devices.push_back(std::move(info));
    }
    return devices;
  }

  X_RESULT GetCapabilities(uint32_t user_index, uint32_t flags,
                           X_INPUT_CAPABILITIES* out_caps) override {
    (void)flags;
    if (!out_caps) return X_ERROR_BAD_ARGUMENTS;
    std::lock_guard<std::mutex> lock(mutex_);
    if (!ControllerForSlot(user_index)) return X_ERROR_DEVICE_NOT_CONNECTED;

    std::memset(out_caps, 0, sizeof(*out_caps));
    out_caps->type = XINPUT_DEVTYPE_GAMEPAD;
    out_caps->sub_type = XINPUT_DEVSUBTYPE_GAMEPAD;
    out_caps->gamepad.buttons = 0xFFFF;
    out_caps->gamepad.left_trigger = 0xFF;
    out_caps->gamepad.right_trigger = 0xFF;
    out_caps->gamepad.thumb_lx = static_cast<int16_t>(0xFFFF);
    out_caps->gamepad.thumb_ly = static_cast<int16_t>(0xFFFF);
    out_caps->gamepad.thumb_rx = static_cast<int16_t>(0xFFFF);
    out_caps->gamepad.thumb_ry = static_cast<int16_t>(0xFFFF);
    return X_ERROR_SUCCESS;
  }

  X_RESULT GetState(uint32_t user_index, X_INPUT_STATE* out_state) override {
    if (!out_state) return X_ERROR_BAD_ARGUMENTS;
    std::lock_guard<std::mutex> lock(mutex_);
    GCController* controller = ControllerForSlot(user_index);
    if (!controller) return X_ERROR_DEVICE_NOT_CONNECTED;

    std::memset(out_state, 0, sizeof(*out_state));
    out_state->packet_number = ++packet_number_;
    GCExtendedGamepad* pad = controller.extendedGamepad;
    if (pad) {
      uint16_t buttons = 0;
      if (pad.dpad.up.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_UP;
      if (pad.dpad.down.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_DOWN;
      if (pad.dpad.left.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_LEFT;
      if (pad.dpad.right.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_RIGHT;
      if (pad.buttonMenu.isPressed) buttons |= X_INPUT_GAMEPAD_START;
      if (pad.buttonOptions.isPressed) buttons |= X_INPUT_GAMEPAD_BACK;
      if (pad.leftThumbstickButton.isPressed) buttons |= X_INPUT_GAMEPAD_LEFT_THUMB;
      if (pad.rightThumbstickButton.isPressed) buttons |= X_INPUT_GAMEPAD_RIGHT_THUMB;
      if (pad.leftShoulder.isPressed) buttons |= X_INPUT_GAMEPAD_LEFT_SHOULDER;
      if (pad.rightShoulder.isPressed) buttons |= X_INPUT_GAMEPAD_RIGHT_SHOULDER;
      if (pad.buttonA.isPressed) buttons |= X_INPUT_GAMEPAD_A;
      if (pad.buttonB.isPressed) buttons |= X_INPUT_GAMEPAD_B;
      if (pad.buttonX.isPressed) buttons |= X_INPUT_GAMEPAD_X;
      if (pad.buttonY.isPressed) buttons |= X_INPUT_GAMEPAD_Y;
      out_state->gamepad.buttons = buttons;
      out_state->gamepad.left_trigger = TriggerValue(pad.leftTrigger.value);
      out_state->gamepad.right_trigger = TriggerValue(pad.rightTrigger.value);
      out_state->gamepad.thumb_lx = AxisValue(pad.leftThumbstick.xAxis.value);
      out_state->gamepad.thumb_ly = AxisValue(pad.leftThumbstick.yAxis.value);
      out_state->gamepad.thumb_rx = AxisValue(pad.rightThumbstick.xAxis.value);
      out_state->gamepad.thumb_ry = AxisValue(pad.rightThumbstick.yAxis.value);
    } else if (controller.microGamepad) {
      GCMicroGamepad* micro = controller.microGamepad;
      uint16_t buttons = 0;
      if (micro.dpad.up.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_UP;
      if (micro.dpad.down.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_DOWN;
      if (micro.dpad.left.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_LEFT;
      if (micro.dpad.right.isPressed) buttons |= X_INPUT_GAMEPAD_DPAD_RIGHT;
      if (micro.buttonA.isPressed) buttons |= X_INPUT_GAMEPAD_A;
      if (micro.buttonX.isPressed) buttons |= X_INPUT_GAMEPAD_B;
      out_state->gamepad.buttons = buttons;
    }
    return X_ERROR_SUCCESS;
  }

  X_RESULT SetState(uint32_t user_index, X_INPUT_VIBRATION* vibration) override {
    if (!vibration) return X_ERROR_BAD_ARGUMENTS;
    std::lock_guard<std::mutex> lock(mutex_);
    return ControllerForSlot(user_index) ? X_ERROR_SUCCESS
                                         : X_ERROR_DEVICE_NOT_CONNECTED;
  }

  X_RESULT GetKeystroke(uint32_t user_index, uint32_t flags,
                        X_INPUT_KEYSTROKE* out_keystroke) override {
    (void)flags;
    if (!out_keystroke) return X_ERROR_BAD_ARGUMENTS;
    std::lock_guard<std::mutex> lock(mutex_);
    if (!ControllerForSlot(user_index)) return X_ERROR_DEVICE_NOT_CONNECTED;
    std::memset(out_keystroke, 0, sizeof(*out_keystroke));
    return X_ERROR_EMPTY;
  }

 private:
  GCController* ControllerForSlot(uint32_t slot) const {
    if (slot >= controllers_.size()) return nil;
    GCController* controller = controllers_[slot];
    return controller && (controller.extendedGamepad || controller.microGamepad)
               ? controller
               : nil;
  }

  void OnConnected(GCController* controller) {
    if (!controller) return;
    bool changed = false;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      for (GCController* existing : controllers_) {
        if (existing == controller) return;
      }
      for (GCController*& slot : controllers_) {
        if (!slot) {
          slot = [controller retain];
          changed = true;
          break;
        }
      }
    }
    if (changed) {
      NotifyDevicesChanged();
      const char* name = ControllerName(controller).UTF8String;
      NSLog(@"[XeniOS] GameController attached: %s", name ? name : "unknown");
    }
  }

  void OnDisconnected(GCController* controller) {
    if (!controller) return;
    bool changed = false;
    {
      std::lock_guard<std::mutex> lock(mutex_);
      for (GCController*& slot : controllers_) {
        if (slot == controller) {
          [slot release];
          slot = nil;
          changed = true;
          break;
        }
      }
    }
    if (changed) NotifyDevicesChanged();
  }

  mutable std::mutex mutex_;
  std::array<GCController*, kMaximumControllers> controllers_{};
  std::atomic<uint32_t> packet_number_{0};
  id connect_observer_ = nil;
  id disconnect_observer_ = nil;
};

std::unique_ptr<InputDriver> Create(ui::Window* window, size_t window_z_order) {
  return std::make_unique<IOSGameControllerInputDriver>(window, window_z_order);
}

}  // namespace ios_gamecontroller
}  // namespace hid
}  // namespace xe

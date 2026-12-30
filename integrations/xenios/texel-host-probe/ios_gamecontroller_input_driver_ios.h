#pragma once

#include <memory>

#include "xenia/hid/input_driver.h"

namespace xe {
namespace hid {
namespace ios_gamecontroller {

std::unique_ptr<InputDriver> Create(xe::ui::Window* window,
                                    size_t window_z_order);

}  // namespace ios_gamecontroller
}  // namespace hid
}  // namespace xe

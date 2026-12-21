#import <UIKit/UIKit.h>

#include <memory>
#include <new>

#include "xenia/hid/touch/touch_layout_ios.h"
#include "xenia/ui/ios/app/windowed_app_context_ios.h"
#import "xenia/ui/ios/touch/touch_controls_overlay_ios.h"

namespace {
struct TexelTouchHost {
  std::unique_ptr<xe::hid::touch::IOSTouchRuntimeModel> runtime_model;
  XeniaTouchControlsOverlayView* overlay = nil;
};
}  // namespace

extern "C" void* xe_texel_touch_host_attach(
    xe::ui::IOSWindowedAppContext* context, void* metal_view,
    void* view_controller) {
  if (!context || !metal_view || !view_controller || ![NSThread isMainThread]) {
    return nullptr;
  }
  auto* host = new (std::nothrow) TexelTouchHost();
  if (!host) {
    return nullptr;
  }
  try {
    host->runtime_model =
        std::make_unique<xe::hid::touch::IOSTouchRuntimeModel>();
    context->set_touch_runtime_model(host->runtime_model.get());

    UIView* surface = (UIView*)metal_view;
    UIViewController* controller = (UIViewController*)view_controller;
    XeniaTouchControlsOverlayView* overlay =
        [[XeniaTouchControlsOverlayView alloc]
            initWithRuntimeModel:host->runtime_model.get()];
    if (!overlay) {
      context->set_touch_runtime_model(nullptr);
      delete host;
      return nullptr;
    }
    overlay.frame = controller.view.bounds;
    overlay.autoresizingMask =
        UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    overlay.glassTargetView = surface;
    overlay.pictureFrame = surface.frame;
    [controller.view addSubview:overlay];
    [overlay setGameplayOverlayVisible:YES animated:NO];
    host->overlay = overlay;
    return host;
  } catch (...) {
    context->set_touch_runtime_model(nullptr);
    delete host;
    return nullptr;
  }
}

extern "C" void xe_texel_touch_host_detach(
    void* opaque_host, xe::ui::IOSWindowedAppContext* context) {
  if (!opaque_host) {
    if (context) context->set_touch_runtime_model(nullptr);
    return;
  }
  auto* host = static_cast<TexelTouchHost*>(opaque_host);
  if ([NSThread isMainThread]) {
    [host->overlay setGameplayOverlayVisible:NO animated:NO];
    [host->overlay removeFromSuperview];
  }
  [host->overlay release];
  host->overlay = nil;
  if (context) {
    context->set_touch_runtime_model(nullptr);
  }
  delete host;
}

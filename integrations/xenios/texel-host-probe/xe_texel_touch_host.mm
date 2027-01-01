#import <UIKit/UIKit.h>

#include <dispatch/dispatch.h>
#include <memory>
#include <new>
#include <string>
#include <vector>

#include "xenia/hid/touch/touch_layout_ios.h"
#include "xenia/ui/ios/app/windowed_app_context_ios.h"
#import "xenia/ui/ios/touch/touch_controls_overlay_ios.h"

namespace {
struct TexelTouchHost {
  std::unique_ptr<xe::hid::touch::IOSTouchRuntimeModel> runtime_model;
  XeniaTouchControlsOverlayView* overlay = nil;
  UIViewController* view_controller = nil;  // Owned by Texel.
  void* layout_host = nullptr;
  void* menu_host = nullptr;
};
}  // namespace

extern "C" void* xe_texel_touch_layout_host_create(
    xe::hid::touch::IOSTouchRuntimeModel*, UIViewController*);
extern "C" XeniaIOSTouchLayoutUICoordinator* xe_texel_touch_layout_host_coordinator(void*);
extern "C" void xe_texel_touch_layout_host_set_overlay(void*, XeniaTouchControlsOverlayView*);
extern "C" void xe_texel_touch_layout_host_destroy(void*);
extern "C" void* xe_texel_menu_host_attach(void*, xe::ui::IOSWindowedAppContext*, XeniaTouchControlsOverlayView*);
extern "C" void xe_texel_menu_host_detach(void*);
extern "C" void xe_texel_menu_host_show(void*);
extern "C" void xe_texel_menu_host_hide(void*);
extern "C" void xe_texel_menu_host_set_title(void*, const char*);

extern "C" bool xe_texel_touch_host_prompt_text(
    void* opaque_host, const char* title, const char* description,
    const char* default_text, size_t max_length, std::string* text_out,
    bool* cancelled_out);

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
    host->view_controller = controller;
    host->layout_host = xe_texel_touch_layout_host_create(
        host->runtime_model.get(), controller);
    if (!host->layout_host) {
      context->set_touch_runtime_model(nullptr);
      delete host;
      return nullptr;
    }
    XeniaTouchControlsOverlayView* overlay =
        [[XeniaTouchControlsOverlayView alloc]
            initWithRuntimeModel:host->runtime_model.get()
                 layoutCoordinator:xe_texel_touch_layout_host_coordinator(host->layout_host)];
    if (!overlay) {
      xe_texel_touch_layout_host_destroy(host->layout_host);
      host->layout_host = nullptr;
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
    xe_texel_touch_layout_host_set_overlay(host->layout_host, overlay);
    host->menu_host = xe_texel_menu_host_attach(controller, context, overlay);
    // Route the existing amber XeniOS touch button to Texel's hosted native menu.
    if (host->menu_host) {
      host->overlay.pauseHandler = ^{
        if (host->menu_host) {
          xe_texel_menu_host_show(host->menu_host);
        }
      };
    }
    context->set_keyboard_prompt_callback([host](
        const std::string& title, const std::string& description,
        const std::string& default_text, size_t max_length,
        std::string* text_out, bool* cancelled_out) {
      return xe_texel_touch_host_prompt_text(
          host, title.c_str(), description.c_str(), default_text.c_str(),
          max_length, text_out, cancelled_out);
    });
    return host;
  } catch (...) {
    context->set_keyboard_prompt_callback({});
    if (host->overlay) host->overlay.pauseHandler = nil;
    if (host->menu_host) xe_texel_menu_host_detach(host->menu_host);
    if (host->layout_host) xe_texel_touch_layout_host_destroy(host->layout_host);
    if (host->overlay) {
      [host->overlay removeFromSuperview];
      [host->overlay release];
      host->overlay = nil;
    }
    context->set_touch_runtime_model(nullptr);
    delete host;
    return nullptr;
  }
}

extern "C" bool xe_texel_touch_host_prompt_text(
    void* opaque_host, const char* title, const char* description,
    const char* default_text, size_t max_length, std::string* text_out,
    bool* cancelled_out) {
  auto* host = static_cast<TexelTouchHost*>(opaque_host);
  if (!host || !host->view_controller || [NSThread isMainThread]) {
    if (cancelled_out) *cancelled_out = true;
    return false;
  }

  __block BOOL handled = NO;
  __block BOOL cancelled = YES;
  __block NSString* entered_text = nil;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSString* title_text = [[NSString alloc] initWithUTF8String:title ? title : ""];
  NSString* message_text =
      [[NSString alloc] initWithUTF8String:description ? description : ""];
  NSString* initial_text =
      [[NSString alloc] initWithUTF8String:default_text ? default_text : ""];

  dispatch_async(dispatch_get_main_queue(), ^{
    @autoreleasepool {
      UIViewController* presenter = host->view_controller;
      while (presenter.presentedViewController) {
        presenter = presenter.presentedViewController;
      }
      UIAlertController* alert =
          [UIAlertController alertControllerWithTitle:title_text ?: @""
                                              message:message_text ?: @""
                                       preferredStyle:UIAlertControllerStyleAlert];
      [alert addTextFieldWithConfigurationHandler:^(UITextField* field) {
        field.text = initial_text ?: @"";
        field.autocapitalizationType = UITextAutocapitalizationTypeWords;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
      }];
      [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                                style:UIAlertActionStyleCancel
                                              handler:^(__unused UIAlertAction* action) {
        handled = YES;
        cancelled = YES;
        dispatch_semaphore_signal(semaphore);
      }]];
      [alert addAction:[UIAlertAction actionWithTitle:@"Continue"
                                                style:UIAlertActionStyleDefault
                                              handler:^(__unused UIAlertAction* action) {
        NSString* value = alert.textFields.firstObject.text ?: @"";
        if (max_length > 0 && value.length > max_length) {
          value = [value substringToIndex:max_length];
        }
        entered_text = [value copy];
        handled = YES;
        cancelled = NO;
        dispatch_semaphore_signal(semaphore);
      }]];
      [presenter presentViewController:alert animated:YES completion:^{
        [alert.textFields.firstObject becomeFirstResponder];
      }];
    }
  });

  dispatch_semaphore_wait(semaphore, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
  dispatch_release(semaphore);
#endif
  if (text_out) {
    *text_out = entered_text ? std::string([entered_text UTF8String] ?: "") : "";
  }
  if (cancelled_out) *cancelled_out = cancelled ? true : false;
  [entered_text release];
  [title_text release];
  [message_text release];
  [initial_text release];
  return handled ? true : false;
}

extern "C" void xe_texel_touch_host_detach(
    void* opaque_host, xe::ui::IOSWindowedAppContext* context) {
  if (!opaque_host) {
    if (context) context->set_touch_runtime_model(nullptr);
    return;
  }
  auto* host = static_cast<TexelTouchHost*>(opaque_host);
  if (context) {
    context->set_keyboard_prompt_callback({});
  }
  if ([NSThread isMainThread]) {
    // Clear the block before detaching the objects it references.
    host->overlay.pauseHandler = nil;
    [host->overlay setGameplayOverlayVisible:NO animated:NO];
    [host->overlay removeFromSuperview];
  }
  if (host->menu_host) {
    xe_texel_menu_host_detach(host->menu_host);
    host->menu_host = nullptr;
  }
  if (host->layout_host) {
    xe_texel_touch_layout_host_destroy(host->layout_host);
    host->layout_host = nullptr;
  }
  [host->overlay release];
  host->overlay = nil;
  if (context) {
    context->set_touch_runtime_model(nullptr);
  }
  delete host;
}

extern "C" bool xe_texel_touch_host_show_xbox_menu(void* opaque_host) {
  auto* host = static_cast<TexelTouchHost*>(opaque_host);
  if (!host || !host->menu_host) return false;
  xe_texel_menu_host_show(host->menu_host);
  return true;
}

extern "C" bool xe_texel_touch_host_hide_xbox_menu(void* opaque_host) {
  auto* host = static_cast<TexelTouchHost*>(opaque_host);
  if (!host || !host->menu_host) return false;
  xe_texel_menu_host_hide(host->menu_host);
  return true;
}

extern "C" void xe_texel_touch_host_set_game_title(void* opaque_host, const char* title) {
  auto* host = static_cast<TexelTouchHost*>(opaque_host);
  if (host && host->menu_host) xe_texel_menu_host_set_title(host->menu_host, title);
}

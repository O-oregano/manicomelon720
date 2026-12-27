#!/usr/bin/env python3
"""Add on-device Metal pipeline diagnostics that can be exported from Texel."""
from pathlib import Path

source = Path("xenios/src/xenia/ui/metal/metal_presenter.mm")
text = source.read_text()

if "#include <mutex>" not in text:
    newline = chr(10)
    text = text.replace("#include <atomic>" + newline,
                        "#include <atomic>" + newline + "#include <mutex>" + newline, 1)

helper_anchor = """#endif

DEFINE_bool(metal_presenter_force_10bpc"""
helper = r'''#endif

// Texel diagnostic log is written inside the app's Documents directory so it
// can be exported from the iPhone without Xcode or macOS Console.
static void TexelVideoDiagnostic(const char* event, NSString* detail) {
  static std::mutex write_mutex;
  std::lock_guard<std::mutex> lock(write_mutex);
  @autoreleasepool {
    NSArray<NSString*>* paths =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString* directory = paths.firstObject;
    if (!directory) {
      return;
    }
    NSString* path = [directory stringByAppendingPathComponent:@"XeniOS-video-diagnostics.log"];
    NSString* line = [NSString stringWithFormat:@"%.3f | %s | %@\n",
                                                CACurrentMediaTime(), event,
                                                detail ?: @""];
    NSData* data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
      [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    }
    NSFileHandle* file = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!file) {
      return;
    }
    @try {
      [file seekToEndOfFile];
      [file writeData:data];
    } @catch (NSException* exception) {
      NSLog(@"Texel video diagnostic write failed: %@", exception);
    } @finally {
      [file closeFile];
    }
  }
}

DEFINE_bool(metal_presenter_force_10bpc'''
if text.count(helper_anchor) != 1:
    raise SystemExit("Could not uniquely locate Metal presenter diagnostic helper insertion point")
text = text.replace(helper_anchor, helper, 1)

entry_anchor = """Presenter::PaintResult MetalPresenter::PaintAndPresentImpl(bool execute_ui_drawers) {
  if (!metal_layer_) {
    XELOGW("Metal PaintAndPresentImpl called without connected surface");
    return PaintResult::kNotPresented;
  }

  if (!command_queue_) {
    XELOGW("Metal PaintAndPresentImpl called without command queue");
    return PaintResult::kNotPresented;
  }
"""
entry_replacement = """Presenter::PaintResult MetalPresenter::PaintAndPresentImpl(bool execute_ui_drawers) {
  static std::atomic<uint64_t> texel_paint_entry{0};
  const uint64_t texel_entry = texel_paint_entry.fetch_add(1, std::memory_order_relaxed);
  if (!metal_layer_) {
    if ((texel_entry % 60) == 0) {
      TexelVideoDiagnostic("presenter_no_layer", [NSString stringWithFormat:@"entry=%llu", (unsigned long long)texel_entry]);
    }
    XELOGW("Metal PaintAndPresentImpl called without connected surface");
    return PaintResult::kNotPresented;
  }
  if (!command_queue_) {
    if ((texel_entry % 60) == 0) {
      TexelVideoDiagnostic("presenter_no_command_queue", [NSString stringWithFormat:@"entry=%llu layer=%p", (unsigned long long)texel_entry, metal_layer_]);
    }
    XELOGW("Metal PaintAndPresentImpl called without command queue");
    return PaintResult::kNotPresented;
  }
  if ((texel_entry % 60) == 0) {
    TexelVideoDiagnostic("presenter_entered", [NSString stringWithFormat:@"entry=%llu layer=%p drawable=%.0fx%.0f pixel_format=%lu", (unsigned long long)texel_entry, metal_layer_, metal_layer_.drawableSize.width, metal_layer_.drawableSize.height, (unsigned long)metal_layer_.pixelFormat]);
  }
"""
if text.count(entry_anchor) != 1:
    raise SystemExit("Could not uniquely locate Metal presenter entry point")
text = text.replace(entry_anchor, entry_replacement, 1)

anchor = """  id<CAMetalDrawable> drawable = [metal_layer_ nextDrawable];
  if (!drawable) {
    XELOGW("Metal PaintAndPresentImpl failed to get drawable");
    return PaintResult::kNotPresented;
  }
"""
replacement = """  static std::atomic<uint64_t> texel_diagnostic_frame{0};
  const uint64_t texel_frame =
      texel_diagnostic_frame.fetch_add(1, std::memory_order_relaxed);
  id<CAMetalDrawable> drawable = [metal_layer_ nextDrawable];
  if (!drawable) {
    XELOGW("Metal PaintAndPresentImpl failed to get drawable");
    TexelVideoDiagnostic("drawable_unavailable",
        [NSString stringWithFormat:@"frame=%llu layer=%p bounds=%ux%u drawable=%.0fx%.0f",
         (unsigned long long)texel_frame, metal_layer_,
         surface_width_in_points_, surface_height_in_points_,
         metal_layer_.drawableSize.width, metal_layer_.drawableSize.height]);
    return PaintResult::kNotPresented;
  }
"""
if text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate nextDrawable diagnostic point")
text = text.replace(anchor, replacement, 1)

anchor = """  if (!drawable_texture) {
    XELOGW("Metal PaintAndPresentImpl failed to get drawable texture");
    return PaintResult::kNotPresented;
  }

  id<MTLCommandBuffer> command_buffer"""
replacement = """  if (!drawable_texture) {
    XELOGW("Metal PaintAndPresentImpl failed to get drawable texture");
    TexelVideoDiagnostic("drawable_texture_missing",
        [NSString stringWithFormat:@"frame=%llu", (unsigned long long)texel_frame]);
    return PaintResult::kNotPresented;
  }
  if ((texel_frame % 60) == 0) {
    TexelVideoDiagnostic("drawable_acquired",
        [NSString stringWithFormat:@"frame=%llu texture=%lux%lu format=%lu layer=%.0fx%.0f",
         (unsigned long long)texel_frame,
         (unsigned long)drawable_texture.width, (unsigned long)drawable_texture.height,
         (unsigned long)drawable_texture.pixelFormat,
         metal_layer_.drawableSize.width, metal_layer_.drawableSize.height]);
  }

  id<MTLCommandBuffer> command_buffer"""
if text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate drawable texture diagnostic point")
text = text.replace(anchor, replacement, 1)

anchor = """      guest_output_texture = guest_output_textures_[guest_output_mailbox_index];
      if (hdr_ && hdr_->is_on()) {"""
replacement = """      guest_output_texture = guest_output_textures_[guest_output_mailbox_index];
      if ((texel_frame % 60) == 0) {
        TexelVideoDiagnostic("guest_output_available",
            [NSString stringWithFormat:@"frame=%llu mailbox=%u texture=%lux%lu format=%lu submission=%llu",
             (unsigned long long)texel_frame, guest_output_mailbox_index,
             guest_output_texture ? (unsigned long)guest_output_texture.width : 0,
             guest_output_texture ? (unsigned long)guest_output_texture.height : 0,
             guest_output_texture ? (unsigned long)guest_output_texture.pixelFormat : 0,
             (unsigned long long)await_submission]);
      }
      if (hdr_ && hdr_->is_on()) {"""
if text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate guest output diagnostic point")
text = text.replace(anchor, replacement, 1)

anchor = """  }

  uint32_t drawable_width = static_cast<uint32_t>(drawable_texture.width);"""
replacement = """  }
  if (!guest_output_texture && (texel_frame % 60) == 0) {
    TexelVideoDiagnostic("guest_output_missing",
        [NSString stringWithFormat:@"frame=%llu", (unsigned long long)texel_frame]);
  }

  uint32_t drawable_width = static_cast<uint32_t>(drawable_texture.width);"""
if text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate missing guest output diagnostic point")
text = text.replace(anchor, replacement, 1)

anchor = """  if (!render_encoder) {
    XELOGW("Metal PaintAndPresentImpl failed to create render encoder");
    return PaintResult::kNotPresented;
  }"""
replacement = """  if (!render_encoder) {
    XELOGW("Metal PaintAndPresentImpl failed to create render encoder");
    TexelVideoDiagnostic("render_encoder_failed",
        [NSString stringWithFormat:@"frame=%llu", (unsigned long long)texel_frame]);
    return PaintResult::kNotPresented;
  }"""
if text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate render encoder diagnostic point")
text = text.replace(anchor, replacement, 1)

anchor = """  [command_buffer commit];

  return PaintResult::kPresented;"""
replacement = """  if ((texel_frame % 60) == 0) {
    const bool texel_drew_guest_output = draw_guest_output && paint_texture;
    const NSUInteger texel_guest_width = guest_output_texture ? guest_output_texture.width : 0;
    const NSUInteger texel_guest_height = guest_output_texture ? guest_output_texture.height : 0;
    TexelVideoDiagnostic("present_submitted",
        [NSString stringWithFormat:@"frame=%llu guest_drawn=%d guest_texture=%lux%lu drawable=%lux%lu",
         (unsigned long long)texel_frame, texel_drew_guest_output,
         (unsigned long)texel_guest_width, (unsigned long)texel_guest_height,
         (unsigned long)drawable_width, (unsigned long)drawable_height]);
    [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> completed) {
      NSString* error = completed.error ? completed.error.localizedDescription : @"none";
      TexelVideoDiagnostic("gpu_command_completed",
          [NSString stringWithFormat:@"frame=%llu status=%lu error=%@",
           (unsigned long long)texel_frame, (unsigned long)completed.status, error]);
    }];
  }
  [command_buffer commit];

  return PaintResult::kPresented;"""
if text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate command buffer completion diagnostic point")
text = text.replace(anchor, replacement, 1)

source.write_text(text)
print("Installed on-device Metal diagnostics: drawable, guest output, render submission, GPU completion.")


# Instrument the earlier iOS surface connection stage as well. The first pass
# only logged PaintAndPresentImpl, so an empty Metal section could not tell
# whether Xenia ever connected its UIView/CAMetalLayer to the presenter.
surface_source = Path("xenios/src/xenia/ui/ios/game/metal_presenter_surface_ios.mm")
surface_text = surface_source.read_text()

if "#include <mutex>" not in surface_text:
    surface_text = surface_text.replace(
        '#include "xenia/base/logging.h"',
        '#include "xenia/base/logging.h"\n\n#include <mutex>',
        1
    )
if "#import <Foundation/Foundation.h>" not in surface_text:
    surface_text = surface_text.replace(
        '#import <Metal/Metal.h>',
        '#import <Foundation/Foundation.h>\n#import <Metal/Metal.h>',
        1
    )

surface_helper_anchor = """DECLARE_bool(metal_presenter_use_backing_scale);

namespace xe::ui::metal {"""
surface_helper = r'''DECLARE_bool(metal_presenter_use_backing_scale);

static void TexelVideoSurfaceDiagnostic(const char* event, NSString* detail) {
  static std::mutex write_mutex;
  std::lock_guard<std::mutex> lock(write_mutex);
  @autoreleasepool {
    NSArray<NSString*>* paths =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString* directory = paths.firstObject;
    if (!directory) return;
    NSString* path = [directory stringByAppendingPathComponent:@"XeniOS-video-diagnostics.log"];
    NSString* line = [NSString stringWithFormat:@"%.3f | %s | %@\n",
                                                CACurrentMediaTime(), event, detail ?: @""];
    NSData* data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
      [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    }
    NSFileHandle* file = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!file) return;
    @try {
      [file seekToEndOfFile];
      [file writeData:data];
    } @catch (NSException* exception) {
      NSLog(@"Texel surface diagnostic write failed: %@", exception);
    } @finally {
      [file closeFile];
    }
  }
}

namespace xe::ui::metal {'''
if surface_text.count(surface_helper_anchor) != 1:
    raise SystemExit("Could not uniquely locate iOS Metal surface helper insertion point")
surface_text = surface_text.replace(surface_helper_anchor, surface_helper, 1)

connect_anchor = """    bool& is_vsync_implicit_out) {
  if (new_surface.GetType() != Surface::kTypeIndex_iOSUIView) {
    return SurfacePaintConnectResult::kFailure;
  }"""
connect_replacement = """    bool& is_vsync_implicit_out) {
  TexelVideoSurfaceDiagnostic(
      "surface_connect_entered",
      [NSString stringWithFormat:@"surface_type=%u expected_type=%u size=%ux%u",
       static_cast<unsigned>(new_surface.GetType()),
       static_cast<unsigned>(Surface::kTypeIndex_iOSUIView),
       new_surface_width, new_surface_height]);
  if (new_surface.GetType() != Surface::kTypeIndex_iOSUIView) {
    TexelVideoSurfaceDiagnostic("surface_connect_wrong_type", @"Presenter received a non-UIView surface");
    return SurfacePaintConnectResult::kFailure;
  }"""
if surface_text.count(connect_anchor) != 1:
    raise SystemExit("Could not uniquely locate iOS surface connect entry")
surface_text = surface_text.replace(connect_anchor, connect_replacement, 1)

layer_anchor = """  if (!layer) {
    XELOGE("Metal presenter failed to obtain the iOS surface layer");
    return SurfacePaintConnectResult::kFailure;
  }
  UIView* view = surface.view();"""
layer_replacement = """  if (!layer) {
    XELOGE("Metal presenter failed to obtain the iOS surface layer");
    TexelVideoSurfaceDiagnostic("surface_connect_no_layer", @"GetOrCreateMetalLayer returned nil");
    return SurfacePaintConnectResult::kFailure;
  }
  UIView* view = surface.view();
  TexelVideoSurfaceDiagnostic(
      "surface_layer_obtained",
      [NSString stringWithFormat:@"view=%p window=%@ bounds=%@ layer=%p device=%@ drawable=%.0fx%.0f",
       view, view.window ? @"attached" : @"nil",
       NSStringFromCGRect(view.bounds), layer, layer.device.name,
       layer.drawableSize.width, layer.drawableSize.height]);"""
if surface_text.count(layer_anchor) != 1:
    raise SystemExit("Could not uniquely locate iOS surface layer acquisition")
surface_text = surface_text.replace(layer_anchor, layer_replacement, 1)

success_anchor = """  metal_layer_ = layer;
  // iOS synchronizes drawable presentation; displaySyncEnabled is macOS-only."""
success_replacement = """  metal_layer_ = layer;
  TexelVideoSurfaceDiagnostic(
      "surface_connected",
      [NSString stringWithFormat:@"view=%p layer=%p device=%@ pixel_format=%lu bounds=%@ drawable=%.0fx%.0f scale=%.2f",
       view, layer, layer.device.name, (unsigned long)layer.pixelFormat,
       NSStringFromCGRect(view.bounds), layer.drawableSize.width,
       layer.drawableSize.height, scale]);
  // iOS synchronizes drawable presentation; displaySyncEnabled is macOS-only."""
if surface_text.count(success_anchor) != 1:
    raise SystemExit("Could not uniquely locate iOS surface connection success")
surface_text = surface_text.replace(success_anchor, success_replacement, 1)

surface_source.write_text(surface_text)
print("Installed iOS surface-connection diagnostics before Metal frame presentation.")


# Trace the iOS window/display-link path. The Metal presenter emitted no events
# on device, so establish whether Xenia's native window is opening and asking
# the presenter to paint at all.
window_source = Path("xenios/src/xenia/ui/ios/game/window_ios.mm")
window_text = window_source.read_text()
if "#include <atomic>" not in window_text:
    window_text = window_text.replace(
        '#include <algorithm>',
        '#include <algorithm>\n#include <atomic>',
        1
    )
window_helper_anchor = '#include "xenia/ui/ios/app/windowed_app_context_ios.h"\n'
window_helper = r'''
#include "xenia/ui/ios/app/windowed_app_context_ios.h"

static void TexelIOSWindowDiagnostic(const char* event, NSString* detail) {
  @autoreleasepool {
    NSArray<NSString*>* paths =
        NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString* directory = paths.firstObject;
    if (!directory) return;
    NSString* path = [directory stringByAppendingPathComponent:@"XeniOS-video-diagnostics.log"];
    NSString* line = [NSString stringWithFormat:@"%.3f | %s | %@\n",
                                                CACurrentMediaTime(), event, detail ?: @""];
    NSData* data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
      [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    }
    NSFileHandle* file = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!file) return;
    @try {
      [file seekToEndOfFile];
      [file writeData:data];
      [file synchronizeFile];
    } @catch (NSException* exception) {
      NSLog(@"Texel window diagnostic write failed: %@", exception);
    } @finally {
      [file closeFile];
    }
  }
}

extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail) {
  NSString* message = detail ? [NSString stringWithUTF8String:detail] : @"";
  TexelIOSWindowDiagnostic(event, message);
}
'''
if window_text.count(window_helper_anchor) != 1:
    raise SystemExit("Could not locate iOS window diagnostic helper insertion point")
window_text = window_text.replace(window_helper_anchor, window_helper, 1)

anchor = '''- (void)displayLinkFired:(CADisplayLink*)link {
  if (_window) {
    _window->TriggerPaint();
  }
}'''
replacement = '''- (void)displayLinkFired:(CADisplayLink*)link {
  static std::atomic<uint64_t> ticks{0};
  const uint64_t tick = ticks.fetch_add(1, std::memory_order_relaxed);
  if ((tick % 60) == 0) {
    TexelIOSWindowDiagnostic("ios_display_link_tick",
        [NSString stringWithFormat:@"tick=%llu window=%p paused=%d",
         (unsigned long long)tick, _window, link.paused]);
  }
  if (_window) {
    _window->TriggerPaint();
  }
}'''
if window_text.count(anchor) != 1:
    raise SystemExit("Could not locate iOS display link callback")
window_text = window_text.replace(anchor, replacement, 1)

anchor = '''  SetupDisplayLink();

  XELOGI("iOSWindow: Opened ({}x{} drawable, view_bounds={}x{} @ {:.0f}x scale)", width, height,'''
replacement = '''  SetupDisplayLink();
  TexelIOSWindowDiagnostic("ios_window_opened",
      [NSString stringWithFormat:@"view=%p controller=%p bounds=%@ drawable=%ux%u scale=%.2f",
       view_, view_controller_, NSStringFromCGRect(bounds), width, height, scale]);

  XELOGI("iOSWindow: Opened ({}x{} drawable, view_bounds={}x{} @ {:.0f}x scale)", width, height,'''
if window_text.count(anchor) != 1:
    raise SystemExit("Could not locate iOS window opened point")
window_text = window_text.replace(anchor, replacement, 1)

anchor = '''std::unique_ptr<Surface> iOSWindow::CreateSurfaceImpl(Surface::TypeFlags allowed_types) {
  if (!view_) {
    return nullptr;
  }
  if (allowed_types & (1 << Surface::kTypeIndex_iOSUIView)) {
    return std::make_unique<iOSUIViewSurface>(view_);
  }
  return nullptr;
}'''
replacement = '''std::unique_ptr<Surface> iOSWindow::CreateSurfaceImpl(Surface::TypeFlags allowed_types) {
  TexelIOSWindowDiagnostic("ios_window_create_surface_requested",
      [NSString stringWithFormat:@"view=%p allowed_types=0x%x ios_uiview_bit=0x%x",
       view_, allowed_types, (1u << Surface::kTypeIndex_iOSUIView)]);
  if (!view_) {
    TexelIOSWindowDiagnostic("ios_window_create_surface_no_view", @"Native view is nil");
    return nullptr;
  }
  if (allowed_types & (1 << Surface::kTypeIndex_iOSUIView)) {
    TexelIOSWindowDiagnostic("ios_window_create_surface",
        [NSString stringWithFormat:@"view=%p bounds=%@", view_, NSStringFromCGRect(view_.bounds)]);
    return std::make_unique<iOSUIViewSurface>(view_);
  }
  TexelIOSWindowDiagnostic("ios_window_create_surface_unsupported",
      [NSString stringWithFormat:@"allowed_types=0x%x ios_uiview_bit=0x%x",
       allowed_types, (1u << Surface::kTypeIndex_iOSUIView)]);
  return nullptr;
}'''
if window_text.count(anchor) != 1:
    raise SystemExit("Could not locate iOS surface creation point")
window_text = window_text.replace(anchor, replacement, 1)

anchor = '''void iOSWindow::TriggerPaint() {
  paint_request_pending_.store(false, std::memory_order_release);
  OnPaint();
}'''
replacement = '''void iOSWindow::TriggerPaint() {
  static std::atomic<uint64_t> paints{0};
  const uint64_t paint = paints.fetch_add(1, std::memory_order_relaxed);
  if ((paint % 60) == 0) {
    TexelIOSWindowDiagnostic("ios_window_trigger_paint",
        [NSString stringWithFormat:@"paint=%llu", (unsigned long long)paint]);
  }
  paint_request_pending_.store(false, std::memory_order_release);
  OnPaint();
}'''
if window_text.count(anchor) != 1:
    raise SystemExit("Could not locate iOS TriggerPaint point")
window_text = window_text.replace(anchor, replacement, 1)

window_source.write_text(window_text)
print("Installed iOS window, surface creation, and display-link diagnostics.")


# Instrument generic Window lifecycle ownership of presenter_surface_.
window_core = Path("xenios/src/xenia/ui/window.cc")
core_text = window_core.read_text()
decl_anchor = '#include "xenia/ui/presenter.h"'
if core_text.count(decl_anchor) != 1:
    raise SystemExit("Could not locate Window presenter include for diagnostics")
core_text = core_text.replace(
    decl_anchor,
    decl_anchor + '\n\nextern "C" void TexelIOSWindowDiagnosticCString(const char*, const char*);',
    1
)
anchor = '''void Window::SetPresenter(Presenter* presenter) {
  if (presenter_ == presenter) {
    return;
  }'''
replacement = '''void Window::SetPresenter(Presenter* presenter) {
  TexelIOSWindowDiagnosticCString("window_set_presenter_entered",
      presenter ? "new presenter is non-null" : "new presenter is null");
  if (presenter_ == presenter) {
    TexelIOSWindowDiagnosticCString("window_set_presenter_unchanged", "presenter pointer unchanged");
    return;
  }'''
if core_text.count(anchor) != 1: raise SystemExit("Could not locate Window::SetPresenter")
core_text = core_text.replace(anchor, replacement, 1)
anchor = '''  presenter_ = presenter;
  if (presenter_) {
    presenter_surface_ = CreateSurface(presenter_->GetSupportedSurfaceTypes());
    presenter_->SetWindowSurfaceFromUIThread(this, presenter_surface_.get());
  }
}'''
replacement = '''  presenter_ = presenter;
  if (presenter_) {
    presenter_surface_ = CreateSurface(presenter_->GetSupportedSurfaceTypes());
    TexelIOSWindowDiagnosticCString(
        presenter_surface_ ? "window_set_presenter_surface_created"
                           : "window_set_presenter_surface_failed",
        "SetPresenter CreateSurface result");
    presenter_->SetWindowSurfaceFromUIThread(this, presenter_surface_.get());
  }
}'''
if core_text.count(anchor) != 1: raise SystemExit("Could not locate SetPresenter surface creation")
core_text = core_text.replace(anchor, replacement, 1)
anchor = '''void Window::OnSurfaceChanged(bool new_surface_potentially_exists) {
  if (!presenter_) {
    return;
  }'''
replacement = '''void Window::OnSurfaceChanged(bool new_surface_potentially_exists) {
  TexelIOSWindowDiagnosticCString("window_surface_changed_entered",
      new_surface_potentially_exists ? "surface may exist" : "surface unavailable");
  if (!presenter_) {
    TexelIOSWindowDiagnosticCString("window_surface_changed_no_presenter", "presenter_ is null");
    return;
  }'''
if core_text.count(anchor) != 1: raise SystemExit("Could not locate Window::OnSurfaceChanged")
core_text = core_text.replace(anchor, replacement, 1)
anchor = '''  presenter_surface_ = CreateSurface(presenter_->GetSupportedSurfaceTypes());
  if (presenter_surface_) {
    presenter_->SetWindowSurfaceFromUIThread(this, presenter_surface_.get());
  }
}'''
replacement = '''  presenter_surface_ = CreateSurface(presenter_->GetSupportedSurfaceTypes());
  TexelIOSWindowDiagnosticCString(
      presenter_surface_ ? "window_surface_changed_surface_created"
                         : "window_surface_changed_surface_failed",
      "OnSurfaceChanged CreateSurface result");
  if (presenter_surface_) {
    presenter_->SetWindowSurfaceFromUIThread(this, presenter_surface_.get());
    TexelIOSWindowDiagnosticCString("window_surface_changed_presenter_connected",
        "SetWindowSurfaceFromUIThread called with surface");
  }
}'''
if core_text.count(anchor) != 1: raise SystemExit("Could not locate OnSurfaceChanged surface creation")
core_text = core_text.replace(anchor, replacement, 1)
anchor = '''void Window::OnPaint(bool force_paint) {
  if (is_painting_) {
    return;
  }
  is_painting_ = true;
  if (presenter_surface_) {
    presenter_->PaintFromUIThread(force_paint);
  }
  is_painting_ = false;
}'''
replacement = '''void Window::OnPaint(bool force_paint) {
  static uint64_t texel_window_paint_count = 0;
  const uint64_t texel_window_paint = texel_window_paint_count++;
  if (is_painting_) {
    return;
  }
  is_painting_ = true;
  if (presenter_surface_) {
    if ((texel_window_paint % 60) == 0) {
      TexelIOSWindowDiagnosticCString("window_paint_with_surface", "presenter_surface_ is non-null");
    }
    presenter_->PaintFromUIThread(force_paint);
  } else if ((texel_window_paint % 60) == 0) {
    TexelIOSWindowDiagnosticCString("window_paint_without_surface", "presenter_surface_ is null");
  }
  is_painting_ = false;
}'''
if core_text.count(anchor) != 1: raise SystemExit("Could not locate Window::OnPaint")
core_text = core_text.replace(anchor, replacement, 1)
window_core.write_text(core_text)
print("Installed generic Window presenter/surface lifecycle diagnostics.")


# Trace the complete touch path: UIKit touch -> resolved XInput state -> HID polling.
# The native overlay and HID driver are already present in the host bridge; this
# instrumentation identifies which boundary is dropping input on the device.
touch_overlay_source = Path("xenios/src/xenia/ui/ios/touch/touch_controls_overlay_ios.mm")
touch_overlay_text = touch_overlay_source.read_text()
if "#include <atomic>" not in touch_overlay_text:
    touch_overlay_text = touch_overlay_text.replace(
        "#include <algorithm>",
        "#include <algorithm>\n#include <atomic>",
        1
    )
touch_diag_decl = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
if touch_diag_decl not in touch_overlay_text:
    include_anchor = '#include "xenia/ui/metal/metal_touch_glass.h"\n'
    if touch_overlay_text.count(include_anchor) != 1:
        raise SystemExit("Could not locate touch overlay diagnostic declaration point")
    touch_overlay_text = touch_overlay_text.replace(
        include_anchor, include_anchor + "\n" + touch_diag_decl, 1
    )

touch_begin_anchor = """- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)__unused event {
  if (!runtime_model_ || !gameplay_overlay_active_) {
    return;
  }

  const auto& controls = runtime_model_->layout().controls;"""
touch_begin_replacement = """- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)__unused event {
  if (!runtime_model_ || !gameplay_overlay_active_) {
    TexelIOSWindowDiagnosticCString("touch_began_ignored", "runtime model missing or gameplay overlay inactive");
    return;
  }

  const auto& controls = runtime_model_->layout().controls;
  std::string touch_detail = "touches=" + std::to_string(touches.count) +
      " controls=" + std::to_string(controls.size()) +
      " control_views=" + std::to_string(control_views_.count) +
      " bounds=" + std::to_string(static_cast<int>(self.bounds.size.width)) + "x" +
      std::to_string(static_cast<int>(self.bounds.size.height));
  TexelIOSWindowDiagnosticCString("touch_began", touch_detail.c_str());"""
if touch_overlay_text.count(touch_begin_anchor) != 1:
    raise SystemExit("Could not uniquely locate touch began handler")
touch_overlay_text = touch_overlay_text.replace(touch_begin_anchor, touch_begin_replacement, 1)

state_anchor = """  runtime_model_->StoreResolvedState(state);
  [self applyCaptureVisualState];
  [self updateDisplayLinkPausedState];
}

// The display link only has work while a finger is down"""
state_replacement = """  runtime_model_->StoreResolvedState(state);
  static std::atomic<uint64_t> texel_touch_publish_count{0};
  const uint64_t texel_touch_publish =
      texel_touch_publish_count.fetch_add(1, std::memory_order_relaxed);
  if ((texel_touch_publish % 30) == 0 || state.buttons || state.left_trigger ||
      state.right_trigger || state.thumb_lx || state.thumb_ly ||
      state.thumb_rx || state.thumb_ry) {
    std::string touch_detail =
        "gameplay=" + std::to_string(state.gameplay_enabled) +
        " buttons=" + std::to_string(state.buttons) +
        " lt=" + std::to_string(state.left_trigger) +
        " rt=" + std::to_string(state.right_trigger) +
        " lx=" + std::to_string(state.thumb_lx) +
        " ly=" + std::to_string(state.thumb_ly) +
        " rx=" + std::to_string(state.thumb_rx) +
        " ry=" + std::to_string(state.thumb_ry) +
        " captures=" + std::to_string(active_captures_.size());
    TexelIOSWindowDiagnosticCString("touch_resolved_state", touch_detail.c_str());
  }
  [self applyCaptureVisualState];
  [self updateDisplayLinkPausedState];
}

// The display link only has work while a finger is down"""
if touch_overlay_text.count(state_anchor) != 1:
    raise SystemExit("Could not uniquely locate resolved touch state publication")
touch_overlay_text = touch_overlay_text.replace(state_anchor, state_replacement, 1)
touch_overlay_source.write_text(touch_overlay_text)
print("Installed UIKit touch-event and resolved XInput-state diagnostics.")

touch_driver_source = Path("xenios/src/xenia/hid/touch/touch_input_driver_ios.cc")
touch_driver_text = touch_driver_source.read_text()
if "#include <atomic>" not in touch_driver_text:
    touch_driver_text = touch_driver_text.replace(
        "#include <algorithm>",
        "#include <algorithm>\n#include <atomic>",
        1
    )
driver_decl = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
if driver_decl not in touch_driver_text:
    include_anchor = '#include "xenia/ui/virtual_key.h"\n'
    if touch_driver_text.count(include_anchor) != 1:
        raise SystemExit("Could not locate touch HID diagnostic declaration point")
    touch_driver_text = touch_driver_text.replace(
        include_anchor, include_anchor + "\n" + driver_decl, 1
    )
driver_anchor = """  IOSTouchResolvedState state = runtime_model_->LoadResolvedState();
  std::memset(out_state, 0, sizeof(*out_state));"""
driver_replacement = """  IOSTouchResolvedState state = runtime_model_->LoadResolvedState();
  static std::atomic<uint64_t> texel_touch_poll_count{0};
  const uint64_t texel_touch_poll =
      texel_touch_poll_count.fetch_add(1, std::memory_order_relaxed);
  if ((texel_touch_poll % 120) == 0 || state.buttons || state.left_trigger ||
      state.right_trigger || state.thumb_lx || state.thumb_ly ||
      state.thumb_rx || state.thumb_ry) {
    std::string touch_detail =
        "gameplay=" + std::to_string(state.gameplay_enabled) +
        " buttons=" + std::to_string(state.buttons) +
        " lt=" + std::to_string(state.left_trigger) +
        " rt=" + std::to_string(state.right_trigger) +
        " lx=" + std::to_string(state.thumb_lx) +
        " ly=" + std::to_string(state.thumb_ly) +
        " rx=" + std::to_string(state.thumb_rx) +
        " ry=" + std::to_string(state.thumb_ry);
    TexelIOSWindowDiagnosticCString("touch_hid_poll", touch_detail.c_str());
  }
  std::memset(out_state, 0, sizeof(*out_state));"""
if touch_driver_text.count(driver_anchor) != 1:
    raise SystemExit("Could not uniquely locate touch HID state read")
touch_driver_text = touch_driver_text.replace(driver_anchor, driver_replacement, 1)
touch_driver_source.write_text(touch_driver_text)
print("Installed XInput HID polling diagnostics.")



# Trace the iOS composite input driver before SDL itself. This is the layer
# that creates and owns the physical SDL driver, and can silently fall back to
# touch when physical setup or enumeration fails.
ios_input_source = Path("xenios/src/xenia/hid/touch/touch_hid_ios.cc")
ios_input_text = ios_input_source.read_text()
ios_decl = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
if ios_decl not in ios_input_text:
    include_anchor = '#include "xenia/hid/touch/touch_hid_ios.h"\n'
    if ios_input_text.count(include_anchor) != 1:
        raise SystemExit("Could not locate iOS composite input driver includes")
    ios_input_text = ios_input_text.replace(include_anchor, include_anchor + '\n' + ios_decl, 1)

anchor = """  X_STATUS Setup() override {
    if (physical_ && XFAILED(physical_->Setup())) {
      physical_.reset();
    }
    if (physical_) {
      physical_->set_devices_changed_callback(
          [this]() { NotifyDevicesChanged(); });
    }
    return touch_->Setup();
  }"""
replacement = """  X_STATUS Setup() override {
    TexelIOSWindowDiagnosticCString("ios_input_driver_setup_enter", "composite touch/physical driver Setup entered");
    X_STATUS physical_result = X_STATUS_UNSUCCESSFUL;
    if (physical_) {
      physical_result = physical_->Setup();
      std::string detail = "physical_setup_status=" + std::to_string(static_cast<int>(physical_result));
      TexelIOSWindowDiagnosticCString(XSUCCEEDED(physical_result) ? "ios_physical_setup_ok" : "ios_physical_setup_failed", detail.c_str());
      if (XFAILED(physical_result)) {
        physical_.reset();
      }
    } else {
      TexelIOSWindowDiagnosticCString("ios_physical_driver_missing", "SDL physical driver factory returned null");
    }
    if (physical_) {
      physical_->set_devices_changed_callback(
          [this]() { NotifyDevicesChanged(); });
    }
    const X_STATUS touch_result = touch_->Setup();
    TexelIOSWindowDiagnosticCString(XSUCCEEDED(touch_result) ? "ios_touch_setup_ok" : "ios_touch_setup_failed",
        ("touch_setup_status=" + std::to_string(static_cast<int>(touch_result))).c_str());
    return touch_result;
  }"""
if ios_input_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate iOS composite driver Setup")
ios_input_text = ios_input_text.replace(anchor, replacement, 1)

anchor = """  std::vector<InputDeviceInfo> EnumerateDevices() override {
    auto devices = physical_ ? physical_->EnumerateDevices()
                             : std::vector<InputDeviceInfo>{};
    if (devices.empty()) {
      devices = touch_->EnumerateDevices();"""
replacement = """  std::vector<InputDeviceInfo> EnumerateDevices() override {
    auto devices = physical_ ? physical_->EnumerateDevices()
                             : std::vector<InputDeviceInfo>{};
    std::string physical_detail = "physical_driver=" + std::to_string(physical_ != nullptr) +
        " physical_devices=" + std::to_string(devices.size());
    TexelIOSWindowDiagnosticCString("ios_physical_enumeration", physical_detail.c_str());
    if (devices.empty()) {
      devices = touch_->EnumerateDevices();
      TexelIOSWindowDiagnosticCString("ios_touch_fallback_enumerated",
          ("touch_devices=" + std::to_string(devices.size())).c_str());"""
if ios_input_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate iOS composite EnumerateDevices")
ios_input_text = ios_input_text.replace(anchor, replacement, 1)
ios_input_source.write_text(ios_input_text)
print("Installed iOS composite-driver setup and fallback diagnostics.")

# Trace external Bluetooth controllers through SDL3 and into the XInput state
# consumed by Xbox 360 titles. XeniOS already uses SDL3/GameController on iOS;
# this instruments that existing path rather than adding a second controller API.
sdl_source = Path("xenios/src/xenia/hid/sdl/sdl_input_driver.cc")
sdl_text = sdl_source.read_text()
if "#include <atomic>" not in sdl_text:
    sdl_text = sdl_text.replace(
        "#include <algorithm>",
        "#include <algorithm>\n#include <atomic>",
        1
    )
sdl_decl = 'extern "C" void TexelIOSWindowDiagnosticCString(const char* event, const char* detail);\n'
if sdl_decl not in sdl_text:
    include_anchor = '#include "xenia/ui/window.h"\n'
    if sdl_text.count(include_anchor) != 1:
        raise SystemExit("Could not locate SDL input diagnostic declaration point")
    sdl_text = sdl_text.replace(
        include_anchor, include_anchor + "\n" + sdl_decl, 1
    )

# Trace the blocking edge between SDL's caller and its worker without changing
# the existing wait or dispatch behavior.
setup_anchor = """X_STATUS SDLInputDriver::Setup() {
  std::promise<X_STATUS> init_promise;"""
setup_replacement = """X_STATUS SDLInputDriver::Setup() {
  TexelIOSWindowDiagnosticCString("bluetooth_sdl_setup_begin", "SDLInputDriver::Setup entered");
  std::promise<X_STATUS> init_promise;"""
if sdl_text.count(setup_anchor) != 1:
    raise SystemExit("Could not uniquely locate SDLInputDriver::Setup")
sdl_text = sdl_text.replace(setup_anchor, setup_replacement, 1)

wait_anchor = """  sdl_thread_ = std::thread(&SDLInputDriver::SDLEventThread, this,
                            std::move(init_promise));
  const X_STATUS result = init_future.get();"""
wait_replacement = """  sdl_thread_ = std::thread(&SDLInputDriver::SDLEventThread, this,
                            std::move(init_promise));
  TexelIOSWindowDiagnosticCString("bluetooth_sdl_setup_wait_begin",
      "SDL worker started; caller waiting on init_future");
  const X_STATUS result = init_future.get();
  TexelIOSWindowDiagnosticCString("bluetooth_sdl_setup_wait_return",
      ("SDL worker initialization status=" +
       std::to_string(static_cast<int>(result))).c_str());"""
if sdl_text.count(wait_anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL initialization future wait")
sdl_text = sdl_text.replace(wait_anchor, wait_replacement, 1)

gamepad_anchor = """bool InitSDLGamepadOnMainThread() {
  bool result;
  auto init = [](void* context) {
    *static_cast<bool*>(context) = SDL_InitSubSystem(SDL_INIT_GAMEPAD);
  };
  if (pthread_main_np()) {
    init(&result);
  } else {
    dispatch_sync_f(dispatch_get_main_queue(), &result, init);
  }
  return result;
}"""
gamepad_replacement = """bool InitSDLGamepadOnMainThread() {
  bool result;
  auto init = [](void* context) {
    TexelIOSWindowDiagnosticCString("bluetooth_sdl_gamepad_main_callback_enter",
        "SDL Gamepad initialization callback entered");
    const bool initialized = SDL_InitSubSystem(SDL_INIT_GAMEPAD);
    *static_cast<bool*>(context) = initialized;
    TexelIOSWindowDiagnosticCString(
        initialized ? "bluetooth_sdl_gamepad_main_callback_ok"
                    : "bluetooth_sdl_gamepad_main_callback_failed",
        initialized ? "SDL_INIT_GAMEPAD succeeded" : SDL_GetError());
  };
  if (pthread_main_np()) {
    TexelIOSWindowDiagnosticCString("bluetooth_sdl_gamepad_main_inline",
        "SDL Gamepad initialization already on main thread");
    init(&result);
  } else {
    TexelIOSWindowDiagnosticCString("bluetooth_sdl_dispatch_sync_begin",
        "SDL worker dispatching Gamepad initialization to main");
    dispatch_sync_f(dispatch_get_main_queue(), &result, init);
    TexelIOSWindowDiagnosticCString("bluetooth_sdl_dispatch_sync_return",
        "SDL Gamepad main-thread dispatch returned");
  }
  return result;
}"""
if sdl_text.count(gamepad_anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL Gamepad main-thread initializer")
sdl_text = sdl_text.replace(gamepad_anchor, gamepad_replacement, 1)

# Record SDL startup stages so a missing controller event can be distinguished
# from SDL/GameController initialization failing before enumeration begins.
anchor = """  if (!xe::helper::sdl::SDLHelper::Prepare()) {
    init_result.set_value(X_STATUS_UNSUCCESSFUL);
    return;
  }"""
replacement = """  if (!xe::helper::sdl::SDLHelper::Prepare()) {
    TexelIOSWindowDiagnosticCString("bluetooth_sdl_prepare_failed", SDL_GetError());
    init_result.set_value(X_STATUS_UNSUCCESSFUL);
    return;
  }
  TexelIOSWindowDiagnosticCString("bluetooth_sdl_prepare_ok", "SDLHelper::Prepare succeeded");"""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL Prepare stage")
sdl_text = sdl_text.replace(anchor, replacement, 1)

anchor = """  if (!SDL_InitSubSystem(SDL_INIT_EVENTS)) {
    init_result.set_value(X_STATUS_UNSUCCESSFUL);
    return;
  }
  sdl_events_initialized_ = true;"""
replacement = """  if (!SDL_InitSubSystem(SDL_INIT_EVENTS)) {
    TexelIOSWindowDiagnosticCString("bluetooth_sdl_events_init_failed", SDL_GetError());
    init_result.set_value(X_STATUS_UNSUCCESSFUL);
    return;
  }
  sdl_events_initialized_ = true;
  TexelIOSWindowDiagnosticCString("bluetooth_sdl_events_init_ok", "SDL_INIT_EVENTS initialized");"""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL events initialization")
sdl_text = sdl_text.replace(anchor, replacement, 1)

anchor = """  sdl_gamepad_initialized_ = true;

  LoadGameControllerDB();"""
replacement = """  sdl_gamepad_initialized_ = true;
  TexelIOSWindowDiagnosticCString("bluetooth_sdl_gamepad_init_ok", "SDL_INIT_GAMEPAD initialized");

  LoadGameControllerDB();
  int initial_joystick_count = 0;
  SDL_JoystickID* initial_joysticks = SDL_GetJoysticks(&initial_joystick_count);
  SDL_free(initial_joysticks);
  int initial_gamepad_count = 0;
  SDL_JoystickID* initial_gamepads = SDL_GetGamepads(&initial_gamepad_count);
  SDL_free(initial_gamepads);
  std::string initial_devices = "joysticks=" + std::to_string(initial_joystick_count) +
      " gamepads=" + std::to_string(initial_gamepad_count);
  TexelIOSWindowDiagnosticCString("bluetooth_sdl_initial_enumeration", initial_devices.c_str());"""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL gamepad initialization")
sdl_text = sdl_text.replace(anchor, replacement, 1)

# Capture the first XInput state returned to the guest, including neutral state.
anchor = """  std::memcpy(out_state, &controller->state, sizeof(*out_state));
  return X_ERROR_SUCCESS;
}"""
replacement = """  std::memcpy(out_state, &controller->state, sizeof(*out_state));
  static std::atomic<uint64_t> texel_sdl_state_poll{0};
  const uint64_t poll = texel_sdl_state_poll.fetch_add(1, std::memory_order_relaxed);
  if ((poll % 120) == 0 || out_state->gamepad.buttons ||
      out_state->gamepad.left_trigger || out_state->gamepad.right_trigger ||
      out_state->gamepad.thumb_lx || out_state->gamepad.thumb_ly ||
      out_state->gamepad.thumb_rx || out_state->gamepad.thumb_ry) {
    std::string detail = "slot=" + std::to_string(user_index) +
        " packet=" + std::to_string(out_state->packet_number) +
        " buttons=" + std::to_string(out_state->gamepad.buttons) +
        " lt=" + std::to_string(out_state->gamepad.left_trigger) +
        " rt=" + std::to_string(out_state->gamepad.right_trigger) +
        " lx=" + std::to_string(out_state->gamepad.thumb_lx) +
        " ly=" + std::to_string(out_state->gamepad.thumb_ly) +
        " rx=" + std::to_string(out_state->gamepad.thumb_rx) +
        " ry=" + std::to_string(out_state->gamepad.thumb_ry);
    TexelIOSWindowDiagnosticCString("bluetooth_xinput_state", detail.c_str());
  }
  return X_ERROR_SUCCESS;
}"""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL XInput state return")
sdl_text = sdl_text.replace(anchor, replacement, 1)

# SDL joystick discovery includes devices that have no usable gamepad mapping.
anchor = """      const bool is_controller = SDL_IsGamepad(id);
      XELOGI("""
replacement = """      const bool is_controller = SDL_IsGamepad(id);
      std::string device_detail = std::string("name=") + (name ? name : "?") +
          " instance=" + std::to_string(id) +
          " vendor=" + std::to_string(SDL_GetJoystickVendorForID(id)) +
          " product=" + std::to_string(SDL_GetJoystickProductForID(id)) +
          " mapped=" + std::to_string(is_controller) +
          " guid=" + guid_str;
      TexelIOSWindowDiagnosticCString("bluetooth_joystick_added", device_detail.c_str());
      XELOGI("""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL joystick-added event")
sdl_text = sdl_text.replace(anchor, replacement, 1)

anchor = """  const int xinput_slot = GetXInputSlot(controller);
  XELOGI("""
replacement = """  const int xinput_slot = GetXInputSlot(controller);
  std::string device_detail = std::string("name=") + (controller_name ? controller_name : "?") +
      " instance=" + std::to_string(SDL_GetJoystickID(SDL_GetGamepadJoystick(controller))) +
      " vendor=" + std::to_string(SDL_GetGamepadVendor(controller)) +
      " product=" + std::to_string(SDL_GetGamepadProduct(controller)) +
      " joystick_type=" + std::to_string(static_cast<int>(joy_type)) +
      " gamepad_type=" + std::to_string(static_cast<int>(SDL_GetGamepadType(controller))) +
      " xinput_slot=" + std::to_string(xinput_slot) +
      " guid=" + guid_str;
  TexelIOSWindowDiagnosticCString("bluetooth_gamepad_opened", device_detail.c_str());
  XELOGI("""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL gamepad open point")
sdl_text = sdl_text.replace(anchor, replacement, 1)

anchor = """    state.state_changed = true;
    UpdateXCapabilities(state);

    XELOGI("""
replacement = """    state.state_changed = true;
    UpdateXCapabilities(state);
    std::string assigned_detail = "driver_slot=" + std::to_string(user_id) +
        " subtype=" + std::to_string(state.caps.sub_type) +
        " buttons_cap=" + std::to_string(state.caps.gamepad.buttons) +
        " trigger_caps=" + std::to_string(state.caps.gamepad.left_trigger) +
        "," + std::to_string(state.caps.gamepad.right_trigger);
    TexelIOSWindowDiagnosticCString("bluetooth_gamepad_assigned", assigned_detail.c_str());

    XELOGI("""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL gamepad assignment")
sdl_text = sdl_text.replace(anchor, replacement, 1)

anchor = """    XELOGI("SDL OnControllerDeviceRemoved: \\"{}\\", GUID({}), driver_slot({}).",
           name ? name : "?", guid_str, *idx);"""
replacement = """    std::string removed_detail = std::string("name=") + (name ? name : "?") +
        " driver_slot=" + std::to_string(*idx) + " guid=" + guid_str;
    TexelIOSWindowDiagnosticCString("bluetooth_gamepad_removed", removed_detail.c_str());
    XELOGI("SDL OnControllerDeviceRemoved: \\"{}\\", GUID({}), driver_slot({}).",
           name ? name : "?", guid_str, *idx);"""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL gamepad removal")
sdl_text = sdl_text.replace(anchor, replacement, 1)

# Log actual physical button transitions and sampled analog movement, then
# compare those events with the XInput state above.
anchor = """  controllers_.at(*idx).state_changed = true;
}

void SDLInputDriver::OnControllerDeviceButtonChanged"""
replacement = """  controllers_.at(*idx).state_changed = true;
  static std::atomic<uint64_t> texel_sdl_axis_events{0};
  const uint64_t axis_event = texel_sdl_axis_events.fetch_add(1, std::memory_order_relaxed);
  if ((axis_event % 12) == 0) {
    const auto& state = controllers_.at(*idx).state.gamepad;
    std::string detail = "driver_slot=" + std::to_string(*idx) +
        " axis=" + std::to_string(event.gaxis.axis) +
        " raw=" + std::to_string(event.gaxis.value) +
        " lx=" + std::to_string(state.thumb_lx) +
        " ly=" + std::to_string(state.thumb_ly) +
        " rx=" + std::to_string(state.thumb_rx) +
        " ry=" + std::to_string(state.thumb_ry) +
        " lt=" + std::to_string(state.left_trigger) +
        " rt=" + std::to_string(state.right_trigger);
    TexelIOSWindowDiagnosticCString("bluetooth_axis_motion", detail.c_str());
  }
}

void SDLInputDriver::OnControllerDeviceButtonChanged"""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL axis event completion")
sdl_text = sdl_text.replace(anchor, replacement, 1)

anchor = """  controller.state.gamepad.buttons = xbuttons;
  controller.state_changed = true;
}"""
replacement = """  controller.state.gamepad.buttons = xbuttons;
  controller.state_changed = true;
  std::string detail = "driver_slot=" + std::to_string(*idx) +
      " button=" + std::to_string(event.gbutton.button) +
      " down=" + std::to_string(event.gbutton.down) +
      " xinput_buttons=" + std::to_string(xbuttons);
  TexelIOSWindowDiagnosticCString("bluetooth_button_event", detail.c_str());
}"""
if sdl_text.count(anchor) != 1:
    raise SystemExit("Could not uniquely locate SDL button event completion")
sdl_text = sdl_text.replace(anchor, replacement, 1)

sdl_source.write_text(sdl_text)
print("Installed SDL3 Bluetooth controller discovery, button, axis, and XInput diagnostics.")


# Instrument the original-Xbox XeFu dispatch and the full in-process relaunch.
# These events go to the same exportable Texel diagnostics file as the iOS host.
from pathlib import Path as _Path

_emulator = _Path("xenios/src/xenia/emulator.cc")
_emulator_text = _emulator.read_text()

_decl_anchor = '#include "xenia/emulator.h"'
_decl = _decl_anchor + '\n\nextern "C" void TexelIOSWindowDiagnosticCString(const char*, const char*);'
if _emulator_text.count(_decl_anchor) != 1:
    raise SystemExit("Could not uniquely locate emulator diagnostic declaration point")
if "TexelIOSWindowDiagnosticCString(const char*, const char*)" not in _emulator_text:
    _emulator_text = _emulator_text.replace(_decl_anchor, _decl, 1)

_launch_anchor = """  const auto launcher_info = xe::filesystem::GetInfo(launcher);
  if (!launcher_info ||
      launcher_info->type != xe::filesystem::FileInfo::Type::kFile) {"""
_launch_replacement = """  const auto launcher_info = xe::filesystem::GetInfo(launcher);
  const std::string xefu_detail =
      "requested_xbe=" + std::string(xbe_name) +
      "; selected_launcher=" + xe::path_to_utf8(launcher.filename()) +
      "; launcher_path=" + xe::strip_pii(xe::path_to_utf8(launcher)) +
      "; xefu_root=" + xe::strip_pii(xe::path_to_utf8(xefu_path())) +
      "; launcher_exists=" + (launcher_info ? "true" : "false");
  TexelIOSWindowDiagnosticCString("xenios_xefu_launcher_selected",
                                  xefu_detail.c_str());
  if (!launcher_info ||
      launcher_info->type != xe::filesystem::FileInfo::Type::kFile) {"""
if _emulator_text.count(_launch_anchor) != 1:
    raise SystemExit("Could not uniquely locate LaunchXboxOriginal XeFu launcher selection")
_emulator_text = _emulator_text.replace(_launch_anchor, _launch_replacement, 1)

_relaunch_anchor = """  XELOGI(
      "RelaunchTitle: starting full in-process relaunch, target={}, module={}, "
      "package={}",
      xe::strip_pii(host_path), launch_module, package_path);

  // Tell WaitUntilExit not to fire on_exit when main thread dies."""
_relaunch_replacement = """  XELOGI(
      "RelaunchTitle: starting full in-process relaunch, target={}, module={}, "
      "package={}",
      xe::strip_pii(host_path), launch_module, package_path);
  const std::string relaunch_detail =
      "request=" + std::to_string(request) +
      "; target=" + xe::strip_pii(host_path) +
      "; module=" + launch_module +
      "; package=" + xe::strip_pii(package_path) +
      "; launch_flags=" + std::to_string(launch_flags) +
      "; keep_xbox_game=" + (keep_xbox_game ? "true" : "false");
  TexelIOSWindowDiagnosticCString("xenios_relaunch_begin",
                                  relaunch_detail.c_str());

  // Tell WaitUntilExit not to fire on_exit when main thread dies."""
if _emulator_text.count(_relaunch_anchor) != 1:
    raise SystemExit("Could not uniquely locate RelaunchTitle begin")
_emulator_text = _emulator_text.replace(_relaunch_anchor, _relaunch_replacement, 1)

_shutdown_anchor = """  Shutdown();
  // After Shutdown() closes the title, which reads the game while it's open."""
_shutdown_replacement = """  Shutdown();
  TexelIOSWindowDiagnosticCString("xenios_relaunch_shutdown_complete",
                                  "Emulator::Shutdown returned during relaunch");
  // After Shutdown() closes the title, which reads the game while it's open."""
if _emulator_text.count(_shutdown_anchor) != 1:
    raise SystemExit("Could not uniquely locate relaunch Shutdown completion")
_emulator_text = _emulator_text.replace(_shutdown_anchor, _shutdown_replacement, 1)

_subsystems_anchor = """  if (const X_STATUS result = SetupSubsystems(); XFAILED(result)) {
    XELOGE("RelaunchTitle: setting up subsystems failed: {:08X}", result);
    fail();
    return;
  }

  const std::string launch_package ="""
_subsystems_replacement = """  if (const X_STATUS result = SetupSubsystems(); XFAILED(result)) {
    const std::string detail = "SetupSubsystems failed; status=" +
        std::to_string(static_cast<int32_t>(result));
    TexelIOSWindowDiagnosticCString("xenios_relaunch_subsystems_failed",
                                    detail.c_str());
    XELOGE("RelaunchTitle: setting up subsystems failed: {:08X}", result);
    fail();
    return;
  }
  TexelIOSWindowDiagnosticCString("xenios_relaunch_subsystems_ready",
                                  "SetupSubsystems returned success after relaunch");

  const std::string launch_package ="""
if _emulator_text.count(_subsystems_anchor) != 1:
    raise SystemExit("Could not uniquely locate relaunch SetupSubsystems result")
_emulator_text = _emulator_text.replace(_subsystems_anchor, _subsystems_replacement, 1)

_launch_again_anchor = """  XELOGI("RelaunchTitle: launching '{}'",
         xe::strip_pii(xe::path_to_utf8(launch_target)));
  if (const X_STATUS result = LaunchPath(launch_target, launch_package);
      XFAILED(result)) {
    XELOGE("RelaunchTitle: launching '{}' failed: {:08X}",
           xe::strip_pii(xe::path_to_utf8(launch_target)), result);
    fail();
    return;
  }

  relaunching_ = false;
  XELOGI("RelaunchTitle: relaunch complete");"""
_launch_again_replacement = """  XELOGI("RelaunchTitle: launching '{}'",
         xe::strip_pii(xe::path_to_utf8(launch_target)));
  const std::string launch_again_detail =
      "target=" + xe::strip_pii(xe::path_to_utf8(launch_target)) +
      "; module=" + launch_module +
      "; package=" + xe::strip_pii(launch_package);
  TexelIOSWindowDiagnosticCString("xenios_relaunch_launchpath_begin",
                                  launch_again_detail.c_str());
  if (const X_STATUS result = LaunchPath(launch_target, launch_package);
      XFAILED(result)) {
    const std::string detail = "LaunchPath failed after relaunch; status=" +
        std::to_string(static_cast<int32_t>(result));
    TexelIOSWindowDiagnosticCString("xenios_relaunch_launchpath_failed",
                                    detail.c_str());
    XELOGE("RelaunchTitle: launching '{}' failed: {:08X}",
           xe::strip_pii(xe::path_to_utf8(launch_target)), result);
    fail();
    return;
  }

  relaunching_ = false;
  TexelIOSWindowDiagnosticCString("xenios_relaunch_complete",
                                  "RelaunchTitle completed; relaunching=false");
  XELOGI("RelaunchTitle: relaunch complete");"""
if _emulator_text.count(_launch_again_anchor) != 1:
    raise SystemExit("Could not uniquely locate relaunch LaunchPath result")
_emulator_text = _emulator_text.replace(_launch_again_anchor, _launch_again_replacement, 1)

_fail_anchor = """  auto fail = [this, request]() {
    if (request == relaunch_requests_.load()) {
      ResetTitle();
      on_relaunch_failed();
    }
  };"""
_fail_replacement = """  auto fail = [this, request]() {
    if (request == relaunch_requests_.load()) {
      TexelIOSWindowDiagnosticCString("xenios_relaunch_failed",
                                      "Relaunch failure handler invoked; title will reset");
      ResetTitle();
      on_relaunch_failed();
    }
  };"""
if _emulator_text.count(_fail_anchor) != 1:
    raise SystemExit("Could not uniquely locate relaunch failure handler")
_emulator_text = _emulator_text.replace(_fail_anchor, _fail_replacement, 1)

_emulator.write_text(_emulator_text)
print("Installed original-Xbox XeFu selection and in-process relaunch diagnostics.")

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


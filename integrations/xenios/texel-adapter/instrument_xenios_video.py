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
        [NSString stringWithFormat:@"frame=%llu layer=%p bounds=%.0fx%.0f drawable=%.0fx%.0f",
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

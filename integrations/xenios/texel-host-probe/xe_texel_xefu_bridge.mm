#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#include <atomic>
#include <filesystem>
#include <memory>
#include <mutex>

#include "xenia/base/cvar.h"
#include "xenia/ui/ios/launcher/ios_xefu.h"
#include "xe_texel_xefu.h"

DECLARE_path(storage_root);

namespace {
char kXeFuCoordinatorKey;
std::mutex g_cancel_mutex;
std::weak_ptr<std::atomic<bool>> g_active_cancel;

bool TrySetActiveCancel(const std::shared_ptr<std::atomic<bool>>& cancel) {
  std::lock_guard<std::mutex> lock(g_cancel_mutex);
  if (g_active_cancel.lock()) {
    return false;
  }
  g_active_cancel = cancel;
  return true;
}

void ClearActiveCancel(const std::shared_ptr<std::atomic<bool>>& cancel) {
  std::lock_guard<std::mutex> lock(g_cancel_mutex);
  const auto active = g_active_cancel.lock();
  if (!active || active.get() == cancel.get()) {
    g_active_cancel.reset();
  }
}
}  // namespace

@interface XeTexelXeFuPickerDelegate : NSObject<UIDocumentPickerDelegate> {
 @private
  UIViewController* presenter_;
  xe_texel_xefu_progress_callback progress_callback_;
  xe_texel_xefu_completion_callback completion_callback_;
  void* callback_context_;
  std::shared_ptr<std::atomic<bool>> cancel_;
  BOOL finished_;
}
- (instancetype)initWithPresenter:(UIViewController*)presenter
                         progress:(xe_texel_xefu_progress_callback)progress
                       completion:(xe_texel_xefu_completion_callback)completion
                          context:(void*)context;
- (void)presentPicker;
- (void)finishWithResult:(int32_t)result;
@end

@implementation XeTexelXeFuPickerDelegate

- (instancetype)initWithPresenter:(UIViewController*)presenter
                         progress:(xe_texel_xefu_progress_callback)progress
                       completion:(xe_texel_xefu_completion_callback)completion
                          context:(void*)context {
  self = [super init];
  if (self) {
    presenter_ = [presenter retain];
    progress_callback_ = progress;
    completion_callback_ = completion;
    callback_context_ = context;
    cancel_ = std::make_shared<std::atomic<bool>>(false);
    finished_ = NO;
  }
  return self;
}

- (void)presentPicker {
  UIDocumentPickerViewController* picker = xe::ui::NewIOSXeFuPicker(self);
  [presenter_ presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController*)controller
 didPickDocumentsAtURLs:(NSArray<NSURL*>*)urls {
  (void)controller;
  if (!urls.count) {
    [self finishWithResult:XE_TEXEL_XEFU_CANCELLED];
    return;
  }

  if (!TrySetActiveCancel(cancel_)) {
    [self finishWithResult:XE_TEXEL_XEFU_BUSY];
    return;
  }

  try {
    xe::ui::InstallIOSXeFuAsync(
        urls, cancel_,
        ^(int percent) {
          dispatch_async(dispatch_get_main_queue(), ^{
            if (!finished_ && progress_callback_) {
              progress_callback_(callback_context_, percent);
            }
          });
        },
        ^(void (^answer)(BOOL replace)) {
          dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertController* alert = [UIAlertController
                alertControllerWithTitle:@"¿Reemplazar archivos de compatibilidad?"
                                   message:@"Ya existe una instalación de Xbox original. ¿Quieres reemplazarla con los archivos seleccionados?"
                            preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"Cancelar"
                                                      style:UIAlertActionStyleCancel
                                                    handler:^(__unused UIAlertAction* action) {
                                                      answer(NO);
                                                    }]];
            [alert addAction:[UIAlertAction actionWithTitle:@"Reemplazar"
                                                      style:UIAlertActionStyleDestructive
                                                    handler:^(__unused UIAlertAction* action) {
                                                      answer(YES);
                                                    }]];
            [presenter_ presentViewController:alert animated:YES completion:nil];
          });
        },
        ^(xe::ui::IOSXeFuResult result) {
          dispatch_async(dispatch_get_main_queue(), ^{
            ClearActiveCancel(cancel_);
            [self finishWithResult:static_cast<int32_t>(result)];
          });
        });
  } catch (...) {
    ClearActiveCancel(cancel_);
    [self finishWithResult:XE_TEXEL_XEFU_COPY_FAILED];
  }
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController*)controller {
  (void)controller;
  [self finishWithResult:XE_TEXEL_XEFU_CANCELLED];
}

- (void)finishWithResult:(int32_t)result {
  if (finished_) {
    return;
  }
  finished_ = YES;
  ClearActiveCancel(cancel_);
  [self retain];
  UIViewController* presenter = presenter_;
  xe_texel_xefu_completion_callback callback = completion_callback_;
  void* context = callback_context_;
  completion_callback_ = nullptr;
  callback_context_ = nullptr;
  if (presenter) {
    objc_setAssociatedObject(presenter, &kXeFuCoordinatorKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  }
  if (callback) {
    callback(context, result);
  }
  [self release];
}

- (void)dealloc {
  if (cancel_) {
    cancel_->store(true);
  }
  [presenter_ release];
  [super dealloc];
}

@end

extern "C" int32_t xe_texel_xefu_set_storage_root(const char* storage_root) {
  if (!storage_root || !storage_root[0]) {
    return 1;
  }
  try {
    const std::filesystem::path root(storage_root);
    std::error_code ec;
    std::filesystem::create_directories(root, ec);
    if (ec) {
      return 2;
    }
    cvars::storage_root = root;
    return 0;
  } catch (...) {
    return 2;
  }
}

extern "C" int32_t xe_texel_xefu_read_info(xe_texel_xefu_info* info_out) {
  if (!info_out) {
    return 1;
  }
  try {
    const xe::ui::IOSXeFuInfo info = xe::ui::ReadIOSXeFuInfo();
    info_out->installed = info.installed ? 1 : 0;
    info_out->has_automatic = info.has_automatic ? 1 : 0;
    info_out->reserved = 0;
    info_out->launcher_count = static_cast<uint32_t>(info.launchers.size());
    info_out->size = info.size;
    return 0;
  } catch (...) {
    return 2;
  }
}

extern "C" int32_t xe_texel_xefu_present_picker(
    void* presenter_view_controller,
    xe_texel_xefu_progress_callback progress,
    xe_texel_xefu_completion_callback completion,
    void* context) {
  if (!presenter_view_controller || !completion || ![NSThread isMainThread]) {
    return 1;
  }
  UIViewController* presenter =
      static_cast<UIViewController*>(presenter_view_controller);
  if (objc_getAssociatedObject(presenter, &kXeFuCoordinatorKey)) {
    return 2;
  }
  XeTexelXeFuPickerDelegate* delegate = nil;
  @try {
    delegate = [[XeTexelXeFuPickerDelegate alloc]
        initWithPresenter:presenter
                 progress:progress
               completion:completion
                  context:context];
    objc_setAssociatedObject(presenter, &kXeFuCoordinatorKey, delegate,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [delegate presentPicker];
    [delegate release];
    return 0;
  } @catch (__unused NSException* exception) {
    if (delegate) {
      objc_setAssociatedObject(presenter, &kXeFuCoordinatorKey, nil,
                               OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      [delegate release];
    }
    return 3;
  }
}

extern "C" void xe_texel_xefu_cancel_install(void) {
  std::shared_ptr<std::atomic<bool>> cancel;
  {
    std::lock_guard<std::mutex> lock(g_cancel_mutex);
    cancel = g_active_cancel.lock();
  }
  if (cancel) {
    cancel->store(true);
  }
}

#import <Foundation/Foundation.h>

#include <atomic>
#include <memory>
#include <new>
#include <vector>
#include <filesystem>

#include "xe_texel_host.h"
#include "xenia/ui/ios/launcher/ios_xefu.h"

struct xe_texel_xefu_install {
  std::shared_ptr<std::atomic<bool>> cancel =
      std::make_shared<std::atomic<bool>>(false);
};

extern "C" uint8_t xe_texel_xefu_is_installed(void) {
  try {
    return xe::ui::ReadIOSXeFuLaunchers().installed ? 1 : 0;
  } catch (...) {
    return 0;
  }
}

extern "C" uint64_t xe_texel_xefu_installed_size(void) {
  try {
    return xe::ui::ReadIOSXeFuInfo().size;
  } catch (...) {
    return 0;
  }
}

extern "C" uint8_t xe_texel_xefu_remove(void) {
  try {
    return xe::ui::RemoveIOSXeFu() ? 1 : 0;
  } catch (...) {
    return 0;
  }
}

extern "C" xe_texel_xefu_install* xe_texel_xefu_install_paths(
    const char* const* paths, uint32_t path_count,
    xe_texel_xefu_progress_callback progress_callback,
    xe_texel_xefu_completion_callback completion_callback,
    void* callback_context) {
  if (!paths || !path_count || !completion_callback) {
    return nullptr;
  }

  auto* task = new (std::nothrow) xe_texel_xefu_install();
  if (!task) {
    return nullptr;
  }

  NSMutableArray<NSURL*>* urls = [NSMutableArray arrayWithCapacity:path_count];
  for (uint32_t i = 0; i < path_count; ++i) {
    if (!paths[i] || !paths[i][0]) {
      delete task;
      return nullptr;
    }
    std::error_code filesystem_error;
    const bool is_directory = std::filesystem::is_directory(paths[i], filesystem_error);
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:paths[i]
                                                isDirectory:is_directory
                                              relativeToURL:nil];
    if (!url) {
      delete task;
      return nullptr;
    }
    [urls addObject:url];
  }

  const auto cancel = task->cancel;
  xe::ui::InstallIOSXeFuAsync(
      urls, cancel,
      ^(int percent) {
        if (progress_callback) {
          progress_callback(percent, callback_context);
        }
      },
      nil,
      ^(xe::ui::IOSXeFuResult result) {
        completion_callback(static_cast<int32_t>(result), callback_context);
      });
  return task;
}

extern "C" void xe_texel_xefu_cancel_install(
    xe_texel_xefu_install* install) {
  if (install && install->cancel) {
    install->cancel->store(true);
  }
}

extern "C" void xe_texel_xefu_release_install(
    xe_texel_xefu_install* install) {
  delete install;
}

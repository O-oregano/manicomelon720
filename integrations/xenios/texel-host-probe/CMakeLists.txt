add_library(xenia-texel-host SHARED
  xe_texel_host.cc
  xe_texel_touch_host.mm
  xe_texel_touch_layout_host.mm
  xe_texel_menu_host.mm
  xe_texel_xefu_host.mm
  # Native iOS launcher support objects referenced by the static UI archive.
  # Keep these implementations linked even though Texel owns the app shell.
  "${PROJECT_SOURCE_DIR}/src/xenia/app/game_title_db.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/app/game_title.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/app/game_identity.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/app/title_update_check.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/app/copy_patch_check.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/app/copy_patch_store.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/gpu_lab/gpu_lab_ios.mm"
  "${PROJECT_SOURCE_DIR}/src/xenia/gpu/metal/metal_trace_dump.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/gpu_lab/metal_pass_formats.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/gpu_lab/metal_pass_metrics.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/gpu_lab/metal_trace_viewer.cc"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/gpu_lab/trace_viewer_ios.mm"
  # XeniOS' iOS guest-prompt context and UIKit document picker are host
  # services needed by kernel/core even when the desktop launcher is omitted.
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/app/windowed_app_context_ios.mm"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/shared/ios_alert_actions.mm"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/game/file_picker_ios.mm"
  # Native iOS window/surface implementation reused by the Texel-owned view.
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/game/ios_metal_view.mm"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/game/surface_ios.mm"
  "${PROJECT_SOURCE_DIR}/src/xenia/ui/ios/game/window_ios.mm"
  # Do not compile ios_host_warning_stub.cc: the upstream xenia-ui-ios archive
  # already provides xe_ios_show_host_warning via ios_status_toast.mm.
  ios_host_link_stubs.cc
)
set_target_properties(xenia-texel-host PROPERTIES
  OUTPUT_NAME XeniOS
  FRAMEWORK TRUE
  FRAMEWORK_VERSION A
  MACOSX_FRAMEWORK_IDENTIFIER com.manicomelon720.xenios
  PUBLIC_HEADER "${CMAKE_CURRENT_SOURCE_DIR}/xe_texel_host.h"
)
target_include_directories(xenia-texel-host PUBLIC
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${PROJECT_SOURCE_DIR}/third_party/rapidjson/include"
  # Headers reached through Metal shader translation include glslang/Include/*.
  # The glslang submodule root (not its parent third_party/) is the required prefix.
  "${PROJECT_SOURCE_DIR}/third_party/glslang"
)
xe_embed_compressed_bundle(xenia-texel-host
  "${XENIA_DATA_REPOS_DIR}/x360db/games.json"
  game_db)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${PROJECT_SOURCE_DIR}/assets/xdb/games.json")
xe_embed_compressed_bundle(xenia-texel-host
  "${PROJECT_SOURCE_DIR}/assets/xdb/games.json"
  xbox_db)

target_link_libraries(xenia-texel-host PRIVATE
  xenia-apu
  xenia-apu-phase
  xenia-apu-voice-apple
  xenia-base
  xenia-core
  xenia-cpu
  xenia-cpu-backend-a64
  xenia-gpu
  xenia-gpu-metal
  xenia-hid
  xenia-hid-touch
  xenia-helper-sdl
  xenia-kernel
  xenia-patcher
  xenia-ui
  xenia-ui-ios
  xenia-vfs
  capstone
  fmt
  imgui
  libavcodec
  libavformat
  libavutil
  mspack
  snappy
  xxhash
  "-framework AVFoundation"
  "-framework AudioToolbox"
  "-framework CoreFoundation"
  "-framework Foundation"
  "-framework GameController"
  "-framework Metal"
  "-framework MetalKit"
  "-framework MetricKit"
  "-framework QuartzCore"
  "-framework Security"
  "-framework UIKit"
  "-framework UniformTypeIdentifiers"
)
xe_target_defaults(xenia-texel-host)

add_executable(xenia-texel-host-smoke smoke.cc)
target_link_libraries(xenia-texel-host-smoke PRIVATE xenia-texel-host)
xe_target_defaults(xenia-texel-host-smoke)

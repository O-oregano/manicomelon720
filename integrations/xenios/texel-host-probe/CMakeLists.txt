add_library(xenia-texel-host STATIC
  xe_texel_host.cc
)
target_include_directories(xenia-texel-host PUBLIC
  "${CMAKE_CURRENT_SOURCE_DIR}"
)
target_link_libraries(xenia-texel-host PUBLIC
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
  xenia-kernel
  xenia-patcher
  xenia-ui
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
  "-framework QuartzCore"
  "-framework Security"
)
xe_target_defaults(xenia-texel-host)

add_executable(xenia-texel-host-smoke smoke.cc)
target_link_libraries(xenia-texel-host-smoke PRIVATE xenia-texel-host)
xe_target_defaults(xenia-texel-host-smoke)

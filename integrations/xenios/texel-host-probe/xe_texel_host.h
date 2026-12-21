#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct xe_texel_session xe_texel_session;

typedef enum xe_texel_result {
  XE_TEXEL_OK = 0,
  XE_TEXEL_INVALID_ARGUMENT = 1,
  XE_TEXEL_ALLOCATION_FAILED = 2,
  XE_TEXEL_INIT_FAILED = 3
} xe_texel_result;

uint32_t xe_texel_abi_version(void);
xe_texel_result xe_texel_session_create(
    const char* command_line,
    const char* storage_path,
    const char* content_path,
    const char* cache_path,
    xe_texel_session** out_session);
void xe_texel_session_destroy(xe_texel_session* session);

#ifdef __cplusplus
}
#endif

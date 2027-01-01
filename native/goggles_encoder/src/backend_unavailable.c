/* Used when the build has no H.264 encoder for the target platform. Opening
 * always fails with a clear reason, so the link reports the feed as
 * unavailable instead of appearing to stream. */
#include "backend.h"

#include "platform.h"

const char* ge_backend_name(void) {
  return "none";
}

ge_backend* ge_backend_open(const ge_backend_config* config, ge_access_unit_sink sink, void* user,
                            char* error, size_t error_size) {
  (void) config;
  (void) sink;
  (void) user;
  ge_set_error(error, error_size, "%s", GE_UNAVAILABLE_REASON);
  return NULL;
}

int ge_backend_encode(ge_backend* backend, const ge_nv12_frame* frame, double timestamp_seconds,
                      char* error, size_t error_size) {
  (void) backend;
  (void) frame;
  (void) timestamp_seconds;
  ge_set_error(error, error_size, "%s", GE_UNAVAILABLE_REASON);
  return 0;
}

void ge_backend_close(ge_backend* backend) {
  (void) backend;
}

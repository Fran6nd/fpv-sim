/* The one interface every operating system's H.264 encoder sits behind.
 * Exactly one backend_*.c file is compiled into the library, chosen by the
 * build for the target platform. */
#ifndef GE_BACKEND_H
#define GE_BACKEND_H

#include "h264_nal.h"

#include <stddef.h>
#include <stdint.h>

typedef struct ge_backend ge_backend;

typedef struct ge_backend_config {
  uint32_t width;
  uint32_t height;
  uint32_t fps;
  uint32_t bitrate_bps;
} ge_backend_config;

/* One tightly packed NV12 frame: width*height luma bytes, then width*height/2
 * interleaved chroma bytes. Valid only during ge_backend_encode. */
typedef struct ge_nv12_frame {
  const uint8_t* y;
  const uint8_t* cbcr;
} ge_nv12_frame;

/* Receives one encoded picture as its NAL units, in decoding order. On a
 * keyframe the units start with the SPS and PPS. The units are only valid
 * during the call, which may arrive on a thread the encoder owns. */
typedef void (*ge_access_unit_sink)(void* user, const ge_nal* nals, size_t count,
                                    double timestamp_seconds);

/* Short name of the backend in this build; "none" when there is no encoder. */
const char* ge_backend_name(void);

/* Opens a low-latency encoder: no frame reordering, one keyframe per second.
 * Returns NULL and fills `error` on failure. */
ge_backend* ge_backend_open(const ge_backend_config* config, ge_access_unit_sink sink, void* user,
                            char* error, size_t error_size);

/* Encodes one frame; the backend copies the pixels before returning. Returns
 * 1 on success, 0 with `error` filled on failure. */
int ge_backend_encode(ge_backend* backend, const ge_nv12_frame* frame, double timestamp_seconds,
                      char* error, size_t error_size);

/* Finishes pending frames and releases the encoder. The sink is not called
 * after this returns. */
void ge_backend_close(ge_backend* backend);

#endif

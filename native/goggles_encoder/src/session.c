/* The public session: validates the configuration, converts each pushed frame
 * to NV12, hands it to the platform encoder and sends what comes back as RTP. */
#include "goggles_encoder.h"

#include "backend.h"
#include "pixel_convert.h"
#include "platform.h"
#include "rtp_h264.h"
#include "udp_sender.h"

#include <stdlib.h>
#include <string.h>
#include <time.h>

enum {
  MIN_DIMENSION = 16,
  MAX_DIMENSION = 4096,
  MIN_FPS = 1,
  MAX_FPS = 240,
  MIN_BITRATE_KBPS = 100,
  MAX_BITRATE_KBPS = 100000,
  BITS_PER_KILOBIT = 1000,
  RGBA_BYTES_PER_PIXEL = 4
};

struct goggles_encoder {
  goggles_encoder_config config;
  ge_backend* backend;
  ge_udp_sender* sender;
  uint8_t* nv12;
  ge_rtp_stream rtp;
  /* Guards `rtp` and `stats`: the encoder may deliver on its own thread. */
  ge_mutex lock;
  goggles_encoder_stats stats;
};

const char* goggles_encoder_backend(void) {
  return ge_backend_name();
}

static int in_range(uint32_t value, uint32_t low, uint32_t high) {
  return value >= low && value <= high;
}

static int validate(const goggles_encoder_config* config, char* error, size_t error_size) {
  if (!config) {
    ge_set_error(error, error_size, "no configuration given");
    return 0;
  }
  if (!in_range(config->width, MIN_DIMENSION, MAX_DIMENSION) ||
      !in_range(config->height, MIN_DIMENSION, MAX_DIMENSION) ||
      config->width % 2 != 0 || config->height % 2 != 0) {
    ge_set_error(error, error_size, "frame size %ux%u must be even and between %d and %d pixels",
                 config->width, config->height, MIN_DIMENSION, MAX_DIMENSION);
    return 0;
  }
  if (!in_range(config->fps, MIN_FPS, MAX_FPS)) {
    ge_set_error(error, error_size, "frame rate %u must be between %d and %d", config->fps,
                 MIN_FPS, MAX_FPS);
    return 0;
  }
  if (!in_range(config->bitrate_kbps, MIN_BITRATE_KBPS, MAX_BITRATE_KBPS)) {
    ge_set_error(error, error_size, "bitrate %u kbit/s must be between %d and %d",
                 config->bitrate_kbps, MIN_BITRATE_KBPS, MAX_BITRATE_KBPS);
    return 0;
  }
  if (!config->host || config->host[0] == '\0' || config->port == 0) {
    ge_set_error(error, error_size, "a receiver host and port are required");
    return 0;
  }
  return 1;
}

static void send_packet(void* user, const uint8_t* packet, size_t size) {
  goggles_encoder* encoder = user;
  if (ge_udp_send(encoder->sender, packet, size)) {
    encoder->stats.packets_sent++;
    encoder->stats.bytes_sent += size;
  } else {
    encoder->stats.send_errors++;
  }
}

static void on_access_unit(void* user, const ge_nal* nals, size_t count, double timestamp_seconds) {
  goggles_encoder* encoder = user;
  uint32_t timestamp = ge_rtp_timestamp(timestamp_seconds);

  ge_mutex_lock(&encoder->lock);
  for (size_t index = 0; index < count; index++) {
    ge_rtp_send_nal(&encoder->rtp, nals[index].data, nals[index].size, timestamp,
                    index + 1 == count, send_packet, encoder);
  }
  encoder->stats.frames_encoded++;
  if (ge_contains_idr(nals, count)) {
    encoder->stats.keyframes++;
  }
  ge_mutex_unlock(&encoder->lock);
}

/* RTP asks for an unpredictable stream id and first sequence number so two
 * senders are unlikely to collide; this needs no cryptographic strength. */
static uint32_t stream_identity(const goggles_encoder* encoder) {
  uint64_t mixed = (uint64_t) time(NULL) ^ ((uint64_t) (uintptr_t) encoder << 16) ^
                   (uint64_t) clock();
  mixed ^= mixed >> 33;
  mixed *= 0xff51afd7ed558ccdULL;
  mixed ^= mixed >> 33;
  return (uint32_t) mixed;
}

goggles_encoder* goggles_encoder_start(const goggles_encoder_config* config, char* error,
                                       size_t error_size) {
  if (!validate(config, error, error_size)) {
    return NULL;
  }

  goggles_encoder* encoder = calloc(1, sizeof(*encoder));
  if (!encoder) {
    ge_set_error(error, error_size, "out of memory");
    return NULL;
  }
  encoder->config = *config;
  encoder->config.host = NULL;
  ge_mutex_init(&encoder->lock);

  uint32_t identity = stream_identity(encoder);
  ge_rtp_stream_init(&encoder->rtp, identity, (uint16_t) (identity >> 16));

  ge_backend_config backend_config = {
    .width = config->width,
    .height = config->height,
    .fps = config->fps,
    .bitrate_bps = config->bitrate_kbps * BITS_PER_KILOBIT,
  };

  encoder->nv12 = malloc(ge_nv12_size(config->width, config->height));
  if (!encoder->nv12) {
    ge_set_error(error, error_size, "out of memory");
    goggles_encoder_stop(encoder);
    return NULL;
  }
  encoder->sender = ge_udp_open(config->host, config->port, error, error_size);
  if (!encoder->sender) {
    goggles_encoder_stop(encoder);
    return NULL;
  }
  encoder->backend = ge_backend_open(&backend_config, on_access_unit, encoder, error, error_size);
  if (!encoder->backend) {
    goggles_encoder_stop(encoder);
    return NULL;
  }
  return encoder;
}

static int fail(goggles_encoder* encoder, const char* message) {
  ge_mutex_lock(&encoder->lock);
  ge_set_error(encoder->stats.last_error, sizeof(encoder->stats.last_error), "%s", message);
  ge_mutex_unlock(&encoder->lock);
  return 0;
}

int goggles_encoder_push_rgba(goggles_encoder* encoder, const uint8_t* pixels, size_t stride,
                              double timestamp_seconds) {
  char error[GOGGLES_ENCODER_MESSAGE_SIZE] = "";

  if (!encoder) {
    return 0;
  }
  if (!pixels || stride < (size_t) encoder->config.width * RGBA_BYTES_PER_PIXEL) {
    return fail(encoder, "frame pixels missing or rows shorter than the frame width");
  }

  uint8_t* y = encoder->nv12;
  uint8_t* cbcr = y + (size_t) encoder->config.width * encoder->config.height;
  ge_rgba_to_nv12(pixels, stride, encoder->config.width, encoder->config.height, y, cbcr);

  ge_nv12_frame frame = { .y = y, .cbcr = cbcr };
  if (!ge_backend_encode(encoder->backend, &frame, timestamp_seconds, error, sizeof(error))) {
    return fail(encoder, error);
  }

  ge_mutex_lock(&encoder->lock);
  encoder->stats.frames_pushed++;
  ge_mutex_unlock(&encoder->lock);
  return 1;
}

void goggles_encoder_get_stats(goggles_encoder* encoder, goggles_encoder_stats* stats) {
  if (!stats) {
    return;
  }
  if (!encoder) {
    memset(stats, 0, sizeof(*stats));
    return;
  }
  ge_mutex_lock(&encoder->lock);
  *stats = encoder->stats;
  ge_mutex_unlock(&encoder->lock);
}

void goggles_encoder_stop(goggles_encoder* encoder) {
  if (!encoder) {
    return;
  }
  /* The encoder goes first: it may still deliver pictures to the socket. */
  ge_backend_close(encoder->backend);
  ge_udp_close(encoder->sender);
  free(encoder->nv12);
  ge_mutex_destroy(&encoder->lock);
  free(encoder);
}

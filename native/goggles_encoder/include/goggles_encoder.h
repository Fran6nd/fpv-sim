/*
 * Goggles video encoder: takes the simulator's FPV frames as RGBA pixels,
 * encodes them to H.264 with the operating system's encoder and sends the
 * stream as RTP over UDP (RFC 6184) to a receiver.
 *
 * This is the encoder's C interface. The client reaches it through the Lua
 * module built from src/lua_goggles_encoder.c, a plugin of the client engine
 * (src/bridge/goggles_encoder.lua requires it); the native tests call it
 * directly. It is client-only: the headless server neither builds nor loads
 * it.
 *
 * Ownership: the caller keeps ownership of every pixel buffer it passes in;
 * goggles_encoder_push_rgba copies what it needs before it returns. The
 * session returned by goggles_encoder_start belongs to the caller and must be
 * released with goggles_encoder_stop, which also closes the socket and the
 * operating system's encoder.
 *
 * Threading: one thread at a time may call into a session. Statistics may be
 * read while frames are pushed.
 */
#ifndef GOGGLES_ENCODER_H
#define GOGGLES_ENCODER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define GOGGLES_ENCODER_MESSAGE_SIZE 160

typedef struct goggles_encoder goggles_encoder;

typedef struct goggles_encoder_config {
  uint32_t width;         /* frame width in pixels, even */
  uint32_t height;        /* frame height in pixels, even */
  uint32_t fps;           /* nominal frames per second */
  uint32_t bitrate_kbps;  /* target bitrate, kilobits per second */
  const char* host;       /* receiver host name or address */
  uint16_t port;          /* receiver UDP port */
} goggles_encoder_config;

typedef struct goggles_encoder_stats {
  uint64_t frames_pushed;    /* frames accepted by goggles_encoder_push_rgba */
  uint64_t frames_encoded;   /* access units the encoder produced */
  uint64_t keyframes;        /* of those, how many were IDR pictures */
  uint64_t packets_sent;     /* RTP packets handed to the network */
  uint64_t bytes_sent;       /* RTP bytes handed to the network */
  uint64_t send_errors;      /* RTP packets the network refused */
  char last_error[GOGGLES_ENCODER_MESSAGE_SIZE]; /* most recent failure, or "" */
} goggles_encoder_stats;

/* Name of the encoder this build uses: "videotoolbox", "media-foundation",
 * "vaapi", or "none" when the build has no encoder for this platform. */
const char* goggles_encoder_backend(void);

/* Opens the encoder and the UDP socket. Returns NULL on failure, with the
 * reason written to `error` (at most `error_size` bytes, always terminated). */
goggles_encoder* goggles_encoder_start(
  const goggles_encoder_config* config, char* error, size_t error_size);

/* Encodes and sends one frame. `pixels` is `height` rows of `width` RGBA
 * pixels (8 bits per channel, top row first); rows are `stride` bytes apart.
 * `timestamp_seconds` is the capture time on any monotonic clock. Returns 1
 * when the frame was handed to the encoder, 0 on failure (see last_error). */
int goggles_encoder_push_rgba(
  goggles_encoder* encoder, const uint8_t* pixels, size_t stride, double timestamp_seconds);

void goggles_encoder_get_stats(
  goggles_encoder* encoder, goggles_encoder_stats* stats);

/* Flushes the encoder, closes everything and frees the session. */
void goggles_encoder_stop(goggles_encoder* encoder);

#ifdef __cplusplus
}
#endif

#endif

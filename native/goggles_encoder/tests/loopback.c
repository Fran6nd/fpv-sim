/* End-to-end test of the goggles encoder: pushes synthetic frames through
 * the real operating system encoder and receives the RTP stream on a local
 * UDP socket, then checks that it carries a decodable H.264 stream shape
 * (parameter sets, keyframes, one marked packet per frame, no gaps).
 *
 * Usage: goggles_encoder_loopback [--require] [--dump FILE]
 *   --require    fail, rather than skip, when the encoder cannot be opened
 *   --dump FILE  also write the received stream to FILE in Annex B form
 *
 * Exit status: 0 passed, 1 failed, 77 skipped (no usable encoder here). */
#include "check.h"

#include "goggles_encoder.h"
#include "rtp_h264.h"

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#  include <winsock2.h>
#  include <ws2tcpip.h>
typedef SOCKET test_socket;
#  define TEST_INVALID_SOCKET INVALID_SOCKET
#  define test_close_socket closesocket
#else
#  include <arpa/inet.h>
#  include <netinet/in.h>
#  include <sys/select.h>
#  include <sys/socket.h>
#  include <unistd.h>
typedef int test_socket;
#  define TEST_INVALID_SOCKET (-1)
#  define test_close_socket close
#endif

enum {
  EXIT_SKIPPED = 77,
  WIDTH = 320,
  HEIGHT = 240,
  FPS = 30,
  BITRATE_KBPS = 1000,
  FRAME_COUNT = 45,               /* long enough to span two keyframes */
  RECEIVE_BUFFER_BYTES = 4 << 20,
  DRAIN_WAIT_MS = 2,
  FINAL_WAIT_MS = 300,
  MAX_NAL_BYTES = 1 << 20
};

typedef struct received_stream {
  FILE* dump;
  uint8_t* nal;               /* the fragmented unit being reassembled */
  size_t nal_size;
  int have_sequence;
  uint16_t next_sequence;
  long packets;
  long sequence_gaps;
  long malformed;
  long frames;                /* packets carrying the marker bit */
  long sps;
  long pps;
  long idr;
  long other_slices;
} received_stream;

static void count_nal(received_stream* stream, const uint8_t* nal, size_t size) {
  static const uint8_t start_code[] = { 0, 0, 0, 1 };
  switch (nal[0] & 0x1f) {
    case 7: stream->sps++; break;
    case 8: stream->pps++; break;
    case 5: stream->idr++; break;
    case 1: stream->other_slices++; break;
    default: break;
  }
  if (stream->dump) {
    fwrite(start_code, 1, sizeof(start_code), stream->dump);
    fwrite(nal, 1, size, stream->dump);
  }
}

static void accept_fragment(received_stream* stream, const uint8_t* payload, size_t size) {
  uint8_t indicator = payload[0];
  uint8_t header = payload[1];
  if (header & 0x80) {
    stream->nal[0] = (uint8_t) ((indicator & 0xe0) | (header & 0x1f));
    stream->nal_size = 1;
  }
  if (stream->nal_size == 0 || stream->nal_size + size - 2 > MAX_NAL_BYTES) {
    stream->malformed++;
    return;
  }
  memcpy(stream->nal + stream->nal_size, payload + 2, size - 2);
  stream->nal_size += size - 2;
  if (header & 0x40) {
    count_nal(stream, stream->nal, stream->nal_size);
    stream->nal_size = 0;
  }
}

static void accept_packet(received_stream* stream, const uint8_t* packet, size_t size) {
  if (size <= GE_RTP_HEADER_SIZE + 1 || packet[0] != 0x80 ||
      (packet[1] & 0x7f) != GE_RTP_PAYLOAD_TYPE || size > GE_RTP_MAX_PACKET_SIZE) {
    stream->malformed++;
    return;
  }
  uint16_t sequence = (uint16_t) ((packet[2] << 8) | packet[3]);
  if (stream->have_sequence && sequence != stream->next_sequence) {
    stream->sequence_gaps++;
  }
  stream->have_sequence = 1;
  stream->next_sequence = (uint16_t) (sequence + 1);
  stream->packets++;
  stream->frames += (packet[1] & 0x80) ? 1 : 0;

  const uint8_t* payload = packet + GE_RTP_HEADER_SIZE;
  size_t payload_size = size - GE_RTP_HEADER_SIZE;
  if ((payload[0] & 0x1f) == GE_RTP_FU_A) {
    accept_fragment(stream, payload, payload_size);
  } else {
    count_nal(stream, payload, payload_size);
  }
}

static int wait_readable(test_socket handle, int milliseconds) {
  fd_set readable;
  struct timeval timeout = { milliseconds / 1000, (milliseconds % 1000) * 1000 };
  FD_ZERO(&readable);
  FD_SET(handle, &readable);
  return select((int) handle + 1, &readable, NULL, NULL, &timeout) > 0;
}

static void drain(test_socket handle, received_stream* stream, int wait_ms) {
  uint8_t packet[2048];
  while (wait_readable(handle, wait_ms)) {
    long size = (long) recv(handle, (char*) packet, sizeof(packet), 0);
    if (size <= 0) {
      return;
    }
    accept_packet(stream, packet, (size_t) size);
  }
}

/* Binds a UDP socket on the loopback interface and returns its port. */
static test_socket open_receiver(uint16_t* port) {
  struct sockaddr_in address;
  socklen_t length = sizeof(address);
  int buffer_bytes = RECEIVE_BUFFER_BYTES;
  test_socket handle = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
  if (handle == TEST_INVALID_SOCKET) {
    return handle;
  }
  memset(&address, 0, sizeof(address));
  address.sin_family = AF_INET;
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  setsockopt(handle, SOL_SOCKET, SO_RCVBUF, (const char*) &buffer_bytes, sizeof(buffer_bytes));
  if (bind(handle, (struct sockaddr*) &address, sizeof(address)) != 0 ||
      getsockname(handle, (struct sockaddr*) &address, &length) != 0) {
    test_close_socket(handle);
    return TEST_INVALID_SOCKET;
  }
  *port = ntohs(address.sin_port);
  return handle;
}

/* A moving colour pattern, so successive frames differ and have detail. */
static void paint(uint8_t* pixels, int frame) {
  for (int row = 0; row < HEIGHT; row++) {
    for (int column = 0; column < WIDTH; column++) {
      uint8_t* pixel = pixels + ((size_t) row * WIDTH + column) * 4;
      pixel[0] = (uint8_t) (column + frame * 4);
      pixel[1] = (uint8_t) (row * 2 + frame * 2);
      pixel[2] = (uint8_t) ((column ^ row) + frame);
      pixel[3] = 255;
    }
  }
}

static int run(test_socket receiver, uint16_t port, int require, received_stream* stream) {
  char error[GOGGLES_ENCODER_MESSAGE_SIZE] = "";
  goggles_encoder_config config = {
    .width = WIDTH, .height = HEIGHT, .fps = FPS, .bitrate_kbps = BITRATE_KBPS,
    .host = "127.0.0.1", .port = port,
  };
  goggles_encoder_config odd = config;
  goggles_encoder_stats stats;

  odd.width = WIDTH + 1;
  CHECK(goggles_encoder_start(&odd, error, sizeof(error)) == NULL);
  CHECK(strstr(error, "even") != NULL);

  goggles_encoder* encoder = goggles_encoder_start(&config, error, sizeof(error));
  if (!encoder) {
    printf("loopback: the %s encoder did not open: %s\n", goggles_encoder_backend(), error);
    CHECK(error[0] != '\0');
    if (require) {
      CHECK(encoder != NULL);
      return 1;
    }
    return EXIT_SKIPPED;
  }

  uint8_t* pixels = malloc((size_t) WIDTH * HEIGHT * 4);
  if (!pixels) {
    goggles_encoder_stop(encoder);
    return 1;
  }
  CHECK(goggles_encoder_push_rgba(encoder, NULL, WIDTH * 4, 0.0) == 0);
  for (int frame = 0; frame < FRAME_COUNT; frame++) {
    paint(pixels, frame);
    CHECK(goggles_encoder_push_rgba(encoder, pixels, WIDTH * 4, (double) frame / FPS) == 1);
    drain(receiver, stream, DRAIN_WAIT_MS);
  }
  free(pixels);
  /* Stopping flushes the encoder, so every frame is out before the stats. */
  goggles_encoder_get_stats(encoder, &stats);
  CHECK_EQUAL(FRAME_COUNT, stats.frames_pushed);
  CHECK(strstr(stats.last_error, "frame pixels") != NULL);
  goggles_encoder_stop(encoder);
  drain(receiver, stream, FINAL_WAIT_MS);

  printf("loopback: %s sent %ld packets: %ld frames, %ld SPS, %ld PPS, %ld IDR, %ld other slices\n",
         goggles_encoder_backend(), stream->packets, stream->frames, stream->sps, stream->pps,
         stream->idr, stream->other_slices);
  CHECK_EQUAL(0, stream->malformed);
  CHECK_EQUAL(0, stream->sequence_gaps);
  CHECK_EQUAL(FRAME_COUNT, stream->frames);
  CHECK(stream->sps >= 2);
  CHECK(stream->pps >= 2);
  CHECK(stream->idr >= 2);
  CHECK(stream->other_slices >= FRAME_COUNT - stream->idr);
  return 0;
}

int main(int argc, char** argv) {
  received_stream stream;
  int require = 0;
  uint16_t port = 0;
  memset(&stream, 0, sizeof(stream));

  for (int index = 1; index < argc; index++) {
    if (strcmp(argv[index], "--require") == 0) {
      require = 1;
    } else if (strcmp(argv[index], "--dump") == 0 && index + 1 < argc) {
      stream.dump = fopen(argv[++index], "wb");
      if (!stream.dump) {
        fprintf(stderr, "loopback: cannot write %s\n", argv[index]);
        return 1;
      }
    } else {
      fprintf(stderr, "usage: %s [--require] [--dump FILE]\n", argv[0]);
      return 1;
    }
  }

#if defined(_WIN32)
  WSADATA winsock;
  if (WSAStartup(MAKEWORD(2, 2), &winsock) != 0) {
    fprintf(stderr, "loopback: cannot start Winsock\n");
    return 1;
  }
#endif
  test_socket receiver = open_receiver(&port);
  stream.nal = malloc(MAX_NAL_BYTES);
  if (receiver == TEST_INVALID_SOCKET || !stream.nal) {
    fprintf(stderr, "loopback: cannot open the receiving socket\n");
    return 1;
  }

  int outcome = run(receiver, port, require, &stream);

  test_close_socket(receiver);
  free(stream.nal);
  if (stream.dump) {
    fclose(stream.dump);
  }
#if defined(_WIN32)
  WSACleanup();
#endif
  if (outcome == EXIT_SKIPPED) {
    return check_failures > 0 ? 1 : EXIT_SKIPPED;
  }
  int failed = check_report("goggles encoder loopback");
  return outcome != 0 || failed ? 1 : 0;
}

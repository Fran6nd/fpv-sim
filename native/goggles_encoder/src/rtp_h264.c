#include "rtp_h264.h"

#include <math.h>
#include <string.h>

enum {
  RTP_VERSION_BITS = 0x80,   /* version 2, no padding, no extension, no CSRC */
  RTP_MARKER_BIT = 0x80,
  NAL_HEADER_SIZE = 1,
  NAL_REF_IDC_MASK = 0x60,
  NAL_TYPE_MASK = 0x1f,
  FU_HEADER_SIZE = 2,        /* FU indicator and FU header */
  FU_START_BIT = 0x80,
  FU_END_BIT = 0x40
};

void ge_rtp_stream_init(ge_rtp_stream* stream, uint32_t ssrc, uint16_t first_sequence) {
  stream->ssrc = ssrc;
  stream->sequence = first_sequence;
  stream->payload_type = GE_RTP_PAYLOAD_TYPE;
  stream->max_packet_size = GE_RTP_MAX_PACKET_SIZE;
}

static void write_header(ge_rtp_stream* stream, uint8_t* packet, uint32_t timestamp, int marker) {
  packet[0] = RTP_VERSION_BITS;
  packet[1] = (uint8_t) (stream->payload_type | (marker ? RTP_MARKER_BIT : 0));
  packet[2] = (uint8_t) (stream->sequence >> 8);
  packet[3] = (uint8_t) stream->sequence;
  packet[4] = (uint8_t) (timestamp >> 24);
  packet[5] = (uint8_t) (timestamp >> 16);
  packet[6] = (uint8_t) (timestamp >> 8);
  packet[7] = (uint8_t) timestamp;
  packet[8] = (uint8_t) (stream->ssrc >> 24);
  packet[9] = (uint8_t) (stream->ssrc >> 16);
  packet[10] = (uint8_t) (stream->ssrc >> 8);
  packet[11] = (uint8_t) stream->ssrc;
  stream->sequence++;
}

size_t ge_rtp_send_nal(ge_rtp_stream* stream, const uint8_t* nal, size_t size, uint32_t timestamp,
                       int last_in_frame, ge_rtp_emit emit, void* user) {
  uint8_t packet[GE_RTP_MAX_PACKET_SIZE];
  size_t limit = stream->max_packet_size;

  if (size == 0) {
    return 0;
  }
  if (limit > sizeof(packet)) {
    limit = sizeof(packet);
  }

  if (GE_RTP_HEADER_SIZE + size <= limit) {
    write_header(stream, packet, timestamp, last_in_frame);
    memcpy(packet + GE_RTP_HEADER_SIZE, nal, size);
    emit(user, packet, GE_RTP_HEADER_SIZE + size);
    return 1;
  }

  size_t chunk = limit - GE_RTP_HEADER_SIZE - FU_HEADER_SIZE;
  const uint8_t* payload = nal + NAL_HEADER_SIZE;
  size_t remaining = size - NAL_HEADER_SIZE;
  uint8_t indicator = (uint8_t) ((nal[0] & NAL_REF_IDC_MASK) | GE_RTP_FU_A);
  uint8_t type = (uint8_t) (nal[0] & NAL_TYPE_MASK);
  size_t packets = 0;

  while (remaining > 0) {
    size_t part = remaining < chunk ? remaining : chunk;
    int first = packets == 0;
    int last = part == remaining;
    write_header(stream, packet, timestamp, last && last_in_frame);
    packet[GE_RTP_HEADER_SIZE] = indicator;
    packet[GE_RTP_HEADER_SIZE + 1] =
      (uint8_t) (type | (first ? FU_START_BIT : 0) | (last ? FU_END_BIT : 0));
    memcpy(packet + GE_RTP_HEADER_SIZE + FU_HEADER_SIZE, payload, part);
    emit(user, packet, GE_RTP_HEADER_SIZE + FU_HEADER_SIZE + part);
    payload += part;
    remaining -= part;
    packets++;
  }
  return packets;
}

uint32_t ge_rtp_timestamp(double seconds) {
  double units = floor(seconds * GE_RTP_CLOCK_RATE + 0.5);
  return (uint32_t) (uint64_t) fmod(units < 0 ? 0 : units, 4294967296.0);
}

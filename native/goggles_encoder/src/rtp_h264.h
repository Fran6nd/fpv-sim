/* RTP packetization of H.264 NAL units (RFC 6184, packetization-mode 1):
 * a unit that fits is sent as a single NAL unit packet, a larger one is split
 * into FU-A fragments. */
#ifndef GE_RTP_H264_H
#define GE_RTP_H264_H

#include <stddef.h>
#include <stdint.h>

enum {
  GE_RTP_HEADER_SIZE = 12,
  GE_RTP_PAYLOAD_TYPE = 96,       /* dynamic payload type announced for H.264 */
  GE_RTP_CLOCK_RATE = 90000,      /* RTP timestamp units per second for video */
  GE_RTP_MAX_PACKET_SIZE = 1200,  /* header plus payload; fits any common MTU */
  GE_RTP_FU_A = 28                /* NAL unit type of an FU-A fragment */
};

typedef struct ge_rtp_stream {
  uint32_t ssrc;
  uint16_t sequence;       /* sequence number of the next packet */
  uint8_t payload_type;
  size_t max_packet_size;  /* largest packet to emit, header included */
} ge_rtp_stream;

/* Receives each finished packet; the bytes are only valid during the call. */
typedef void (*ge_rtp_emit)(void* user, const uint8_t* packet, size_t size);

void ge_rtp_stream_init(ge_rtp_stream* stream, uint32_t ssrc, uint16_t first_sequence);

/* Sends one NAL unit (header byte first, no start code) as one or more
 * packets. `last_in_frame` sets the marker bit on the unit's final packet.
 * Returns the number of packets emitted; 0 for an empty unit. */
size_t ge_rtp_send_nal(ge_rtp_stream* stream, const uint8_t* nal, size_t size, uint32_t timestamp,
                       int last_in_frame, ge_rtp_emit emit, void* user);

/* Capture time in seconds to 90 kHz RTP units, wrapping at 32 bits. */
uint32_t ge_rtp_timestamp(double seconds);

#endif

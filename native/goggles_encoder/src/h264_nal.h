/* Splitting encoder output into H.264 NAL units. */
#ifndef GE_H264_NAL_H
#define GE_H264_NAL_H

#include <stddef.h>
#include <stdint.h>

enum {
  GE_NAL_SLICE_IDR = 5,
  GE_NAL_SPS = 7,
  GE_NAL_PPS = 8,
  GE_NAL_TYPE_MASK = 0x1f
};

/* One NAL unit: its header byte followed by the payload, no start code. */
typedef struct ge_nal {
  const uint8_t* data;
  size_t size;
} ge_nal;

/* Finds the NAL units in an Annex B byte stream (units separated by 00 00 01
 * or 00 00 00 01 start codes). Writes up to `capacity` entries pointing into
 * `stream` and returns how many units the stream holds, which may exceed
 * `capacity`. */
size_t ge_split_annex_b(const uint8_t* stream, size_t size, ge_nal* nals, size_t capacity);

/* Finds the NAL units in a length-prefixed stream (each unit preceded by its
 * size as a big-endian integer of `length_size` bytes, 1 to 4). Same return
 * convention as ge_split_annex_b; stops at a truncated unit. */
size_t ge_split_length_prefixed(const uint8_t* stream, size_t size, size_t length_size,
                                ge_nal* nals, size_t capacity);

/* True when any of the units is an IDR slice. */
int ge_contains_idr(const ge_nal* nals, size_t count);

#endif

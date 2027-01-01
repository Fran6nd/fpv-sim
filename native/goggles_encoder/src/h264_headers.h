/* Writers for the H.264 headers an encoder front end has to supply itself
 * when the hardware only produces slice data (the VAAPI path): sequence and
 * picture parameter sets and slice headers, as Annex B NAL units.
 *
 * The stream shape is fixed: progressive frames, 4:2:0, one reference frame,
 * no reordering (picture order count type 2), one slice per picture. */
#ifndef GE_H264_HEADERS_H
#define GE_H264_HEADERS_H

#include <stddef.h>
#include <stdint.h>

enum {
  GE_H264_PROFILE_BASELINE = 66,   /* written as constrained baseline */
  GE_H264_PROFILE_MAIN = 77,
  GE_H264_MACROBLOCK_SIZE = 16,
  GE_H264_LOG2_MAX_FRAME_NUM = 8,
  GE_H264_INITIAL_QP = 26,
  GE_H264_HEADER_CAPACITY = 128    /* bytes; ample for any header written here */
};

typedef struct ge_h264_stream {
  uint32_t width;          /* visible size in pixels, even */
  uint32_t height;
  uint32_t fps;
  int profile;             /* GE_H264_PROFILE_BASELINE or GE_H264_PROFILE_MAIN */
  int cabac;               /* entropy coding: 1 CABAC (main only), 0 CAVLC */
} ge_h264_stream;

typedef struct ge_h264_slice {
  int idr;                 /* 1 for an IDR picture, 0 for a P picture */
  uint32_t frame_num;      /* reference frames since the last IDR */
  uint32_t idr_pic_id;
} ge_h264_slice;

/* A header in Annex B form: start code, NAL header, payload with emulation
 * prevention. `bits` is the exact length; a slice header does not end on a
 * byte boundary because the slice data follows it directly. */
typedef struct ge_h264_header {
  uint8_t data[GE_H264_HEADER_CAPACITY];
  size_t bits;
} ge_h264_header;

uint32_t ge_h264_macroblocks(uint32_t pixels);

/* Smallest level (as level_idc, e.g. 31 for 3.1) whose frame size and
 * macroblock rate limits hold the stream; the highest level when none does. */
int ge_h264_level(uint32_t width, uint32_t height, uint32_t fps);

void ge_h264_write_sps(const ge_h264_stream* stream, ge_h264_header* header);
void ge_h264_write_pps(const ge_h264_stream* stream, ge_h264_header* header);
void ge_h264_write_slice_header(const ge_h264_stream* stream, const ge_h264_slice* slice,
                                ge_h264_header* header);

/* Bit-level writer, exposed for the unit tests. */
typedef struct ge_bit_writer {
  uint8_t* data;
  size_t capacity;   /* bytes */
  size_t bits;       /* bits written so far */
  int zero_run;      /* consecutive zero bytes, for emulation prevention */
  int prevent;       /* insert emulation prevention bytes when set */
} ge_bit_writer;

void ge_bits_init(ge_bit_writer* writer, uint8_t* data, size_t capacity);
void ge_bits_put(ge_bit_writer* writer, uint32_t value, int count);
void ge_bits_put_ue(ge_bit_writer* writer, uint32_t value);
void ge_bits_put_se(ge_bit_writer* writer, int32_t value);

#endif

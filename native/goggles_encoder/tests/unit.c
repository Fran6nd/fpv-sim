/* Unit tests for the platform-independent parts of the goggles encoder:
 * pixel conversion, NAL splitting, RTP packetization and header writing. */
#include "check.h"

#include "h264_headers.h"
#include "h264_nal.h"
#include "pixel_convert.h"
#include "rtp_h264.h"

#include <stdint.h>
#include <string.h>

/* --- pixel conversion ---------------------------------------------------- */

static void test_reference_colours(void) {
  CHECK_EQUAL(16, ge_luma(0, 0, 0));
  CHECK_EQUAL(128, ge_chroma_blue(0, 0, 0));
  CHECK_EQUAL(128, ge_chroma_red(0, 0, 0));

  CHECK_EQUAL(235, ge_luma(255, 255, 255));
  CHECK_EQUAL(128, ge_chroma_blue(255, 255, 255));
  CHECK_EQUAL(128, ge_chroma_red(255, 255, 255));

  /* BT.709 primaries in video range, within one code of the exact values. */
  CHECK(ge_luma(255, 0, 0) >= 62 && ge_luma(255, 0, 0) <= 64);
  CHECK(ge_chroma_blue(255, 0, 0) >= 101 && ge_chroma_blue(255, 0, 0) <= 103);
  CHECK_EQUAL(240, ge_chroma_red(255, 0, 0));
  CHECK(ge_luma(0, 255, 0) >= 172 && ge_luma(0, 255, 0) <= 174);
  CHECK_EQUAL(240, ge_chroma_blue(0, 0, 255));
  CHECK(ge_luma(0, 0, 255) >= 31 && ge_luma(0, 0, 255) <= 33);
}

static void test_greys_carry_no_colour(void) {
  for (uint32_t level = 0; level <= 255; level++) {
    CHECK_EQUAL(128, ge_chroma_blue(level, level, level));
    CHECK_EQUAL(128, ge_chroma_red(level, level, level));
    if (level > 0) {
      CHECK(ge_luma(level, level, level) >= ge_luma(level - 1, level - 1, level - 1));
    }
  }
}

static void test_nv12_layout(void) {
  enum { WIDTH = 4, HEIGHT = 2, STRIDE = WIDTH * 4 + 8 };
  uint8_t rgba[STRIDE * HEIGHT];
  uint8_t y[WIDTH * HEIGHT];
  uint8_t cbcr[WIDTH * HEIGHT / 2];
  memset(rgba, 0x55, sizeof(rgba));  /* the row padding must be ignored */

  /* Left 2x2 block white, right 2x2 block: three red pixels and a black one. */
  for (int row = 0; row < HEIGHT; row++) {
    for (int column = 0; column < WIDTH; column++) {
      uint8_t* pixel = rgba + row * STRIDE + column * 4;
      int white = column < 2;
      int black = row == 1 && column == 3;
      pixel[0] = black ? 0 : 255;
      pixel[1] = white ? 255 : 0;
      pixel[2] = white ? 255 : 0;
      pixel[3] = 255;
    }
  }
  ge_rgba_to_nv12(rgba, STRIDE, WIDTH, HEIGHT, y, cbcr);

  CHECK_EQUAL(12, ge_nv12_size(WIDTH, HEIGHT));
  CHECK_EQUAL(235, y[0]);
  CHECK_EQUAL(235, y[WIDTH + 1]);
  CHECK_EQUAL(ge_luma(255, 0, 0), y[2]);
  CHECK_EQUAL(16, y[WIDTH + 3]);
  CHECK_EQUAL(128, cbcr[0]);
  CHECK_EQUAL(128, cbcr[1]);
  /* Chroma of the right block comes from the block's average colour. */
  CHECK_EQUAL(ge_chroma_blue(191, 0, 0), cbcr[2]);
  CHECK_EQUAL(ge_chroma_red(191, 0, 0), cbcr[3]);
}

/* --- NAL splitting ------------------------------------------------------- */

static void test_annex_b_split(void) {
  const uint8_t stream[] = {
    0, 0, 0, 1, 0x67, 0xaa, 0xbb,
    0, 0, 1, 0x68, 0xcc,
    0, 0, 0, 1, 0x65, 0x11, 0x22, 0x33,
  };
  ge_nal nals[4];
  CHECK_EQUAL(3, ge_split_annex_b(stream, sizeof(stream), nals, 4));
  CHECK_EQUAL(3, nals[0].size);
  CHECK_EQUAL(0x67, nals[0].data[0]);
  CHECK_EQUAL(2, nals[1].size);
  CHECK_EQUAL(0x68, nals[1].data[0]);
  CHECK_EQUAL(4, nals[2].size);
  CHECK_EQUAL(0x33, nals[2].data[3]);
  CHECK(ge_contains_idr(nals, 3));
  CHECK(!ge_contains_idr(nals, 2));
}

static void test_annex_b_edge_cases(void) {
  const uint8_t no_start_code[] = { 0x41, 0x01, 0x02 };
  const uint8_t only_start_code[] = { 0, 0, 0, 1 };
  const uint8_t two[] = { 0, 0, 1, 0x41, 0x9a, 0, 0, 1, 0x41, 0x9b };
  ge_nal nals[1];

  CHECK_EQUAL(0, ge_split_annex_b(no_start_code, sizeof(no_start_code), nals, 1));
  CHECK_EQUAL(0, ge_split_annex_b(only_start_code, sizeof(only_start_code), nals, 1));
  CHECK_EQUAL(0, ge_split_annex_b(NULL, 0, NULL, 0));
  /* Counting works with no room to store, and storing stops at capacity. */
  CHECK_EQUAL(2, ge_split_annex_b(two, sizeof(two), NULL, 0));
  CHECK_EQUAL(2, ge_split_annex_b(two, sizeof(two), nals, 1));
  CHECK_EQUAL(0x9a, nals[0].data[1]);
}

static void test_length_prefixed_split(void) {
  const uint8_t stream[] = { 0, 0, 0, 2, 0x65, 0x01, 0, 0, 0, 1, 0x41 };
  const uint8_t truncated[] = { 0, 0, 0, 2, 0x65, 0x01, 0, 0, 0, 9, 0x41 };
  ge_nal nals[2];

  CHECK_EQUAL(2, ge_split_length_prefixed(stream, sizeof(stream), 4, nals, 2));
  CHECK_EQUAL(2, nals[0].size);
  CHECK_EQUAL(0x65, nals[0].data[0]);
  CHECK_EQUAL(1, nals[1].size);
  CHECK_EQUAL(0x41, nals[1].data[0]);
  CHECK_EQUAL(1, ge_split_length_prefixed(truncated, sizeof(truncated), 4, nals, 2));
  CHECK_EQUAL(0, ge_split_length_prefixed(stream, sizeof(stream), 5, nals, 2));
}

/* --- RTP ----------------------------------------------------------------- */

enum { MAX_CAPTURED = 16 };

typedef struct captured_packets {
  uint8_t data[MAX_CAPTURED][GE_RTP_MAX_PACKET_SIZE];
  size_t size[MAX_CAPTURED];
  size_t count;
} captured_packets;

static void capture(void* user, const uint8_t* packet, size_t size) {
  captured_packets* captured = user;
  if (captured->count < MAX_CAPTURED) {
    memcpy(captured->data[captured->count], packet, size);
    captured->size[captured->count] = size;
  }
  captured->count++;
}

static uint32_t read_u32(const uint8_t* bytes) {
  return ((uint32_t) bytes[0] << 24) | ((uint32_t) bytes[1] << 16) | ((uint32_t) bytes[2] << 8) |
         bytes[3];
}

static void test_rtp_single_nal(void) {
  static captured_packets captured;
  const uint8_t nal[] = { 0x67, 0x42, 0x00, 0x1f };
  ge_rtp_stream stream;
  memset(&captured, 0, sizeof(captured));
  ge_rtp_stream_init(&stream, 0xdeadbeef, 0xffff);

  CHECK_EQUAL(1, ge_rtp_send_nal(&stream, nal, sizeof(nal), 0x01020304, 0, capture, &captured));
  CHECK_EQUAL(1, ge_rtp_send_nal(&stream, nal, sizeof(nal), 0x01020304, 1, capture, &captured));
  CHECK_EQUAL(0, ge_rtp_send_nal(&stream, nal, 0, 0, 1, capture, &captured));
  CHECK_EQUAL(2, captured.count);

  const uint8_t* first = captured.data[0];
  CHECK_EQUAL(GE_RTP_HEADER_SIZE + sizeof(nal), captured.size[0]);
  CHECK_EQUAL(0x80, first[0]);
  CHECK_EQUAL(GE_RTP_PAYLOAD_TYPE, first[1]);
  CHECK_EQUAL(0xff, first[2]);
  CHECK_EQUAL(0xff, first[3]);
  CHECK_EQUAL(0x01020304, read_u32(first + 4));
  CHECK_EQUAL(0xdeadbeef, read_u32(first + 8));
  CHECK(memcmp(first + GE_RTP_HEADER_SIZE, nal, sizeof(nal)) == 0);

  /* The marker bit flags the end of a frame; the sequence number wraps. */
  const uint8_t* second = captured.data[1];
  CHECK_EQUAL(GE_RTP_PAYLOAD_TYPE | 0x80, second[1]);
  CHECK_EQUAL(0, second[2]);
  CHECK_EQUAL(0, second[3]);
}

static void test_rtp_fragmentation(void) {
  static captured_packets captured;
  enum { NAL_SIZE = 3000 };
  uint8_t nal[NAL_SIZE];
  uint8_t rebuilt[NAL_SIZE];
  size_t rebuilt_size = 1;
  ge_rtp_stream stream;

  nal[0] = 0x65;  /* IDR slice, nal_ref_idc 3 */
  for (int index = 1; index < NAL_SIZE; index++) {
    nal[index] = (uint8_t) (index * 7);
  }
  memset(&captured, 0, sizeof(captured));
  ge_rtp_stream_init(&stream, 1, 100);

  size_t packets = ge_rtp_send_nal(&stream, nal, NAL_SIZE, 9000, 1, capture, &captured);
  CHECK_EQUAL(3, packets);
  CHECK_EQUAL(3, captured.count);

  for (size_t index = 0; index < captured.count && index < MAX_CAPTURED; index++) {
    const uint8_t* packet = captured.data[index];
    size_t size = captured.size[index];
    int last = index + 1 == captured.count;
    CHECK(size <= GE_RTP_MAX_PACKET_SIZE);
    CHECK_EQUAL(100 + index, (packet[2] << 8) | packet[3]);
    CHECK_EQUAL(last ? 0x80 : 0, packet[1] & 0x80);
    CHECK_EQUAL(0x60 | GE_RTP_FU_A, packet[GE_RTP_HEADER_SIZE]);
    CHECK_EQUAL(5, packet[GE_RTP_HEADER_SIZE + 1] & 0x1f);
    CHECK_EQUAL(index == 0 ? 0x80 : 0, packet[GE_RTP_HEADER_SIZE + 1] & 0x80);
    CHECK_EQUAL(last ? 0x40 : 0, packet[GE_RTP_HEADER_SIZE + 1] & 0x40);
    size_t payload = size - GE_RTP_HEADER_SIZE - 2;
    if (rebuilt_size + payload <= NAL_SIZE) {
      memcpy(rebuilt + rebuilt_size, packet + GE_RTP_HEADER_SIZE + 2, payload);
    }
    rebuilt_size += payload;
  }
  rebuilt[0] = nal[0];
  CHECK_EQUAL(NAL_SIZE, rebuilt_size);
  CHECK(memcmp(rebuilt, nal, NAL_SIZE) == 0);
}

static void test_rtp_boundary_sizes(void) {
  static captured_packets captured;
  static uint8_t nal[GE_RTP_MAX_PACKET_SIZE];
  ge_rtp_stream stream;
  size_t largest_single = GE_RTP_MAX_PACKET_SIZE - GE_RTP_HEADER_SIZE;
  nal[0] = 0x41;

  memset(&captured, 0, sizeof(captured));
  ge_rtp_stream_init(&stream, 1, 0);
  CHECK_EQUAL(1, ge_rtp_send_nal(&stream, nal, largest_single, 0, 1, capture, &captured));
  CHECK_EQUAL(GE_RTP_MAX_PACKET_SIZE, captured.size[0]);
  CHECK_EQUAL(2, ge_rtp_send_nal(&stream, nal, largest_single + 1, 0, 1, capture, &captured));
}

static void test_rtp_timestamps(void) {
  CHECK_EQUAL(0, ge_rtp_timestamp(0.0));
  CHECK_EQUAL(90000, ge_rtp_timestamp(1.0));
  CHECK_EQUAL(1500, ge_rtp_timestamp(1.0 / 60.0));
  CHECK_EQUAL(0, ge_rtp_timestamp(-1.0));
  /* 2^32 ticks of the 90 kHz clock wrap back to zero. */
  CHECK_EQUAL(90000, ge_rtp_timestamp(4294967296.0 / 90000.0 + 1.0));
}

/* --- H.264 headers ------------------------------------------------------- */

static void test_exp_golomb(void) {
  uint8_t bytes[8];
  ge_bit_writer writer;

  ge_bits_init(&writer, bytes, sizeof(bytes));
  ge_bits_put_ue(&writer, 0);   /* 1 */
  ge_bits_put_ue(&writer, 1);   /* 010 */
  ge_bits_put_ue(&writer, 2);   /* 011 */
  ge_bits_put_ue(&writer, 3);   /* 00100 */
  ge_bits_put_ue(&writer, 7);   /* 0001000 */
  CHECK_EQUAL(19, writer.bits);
  CHECK_EQUAL(0xa6, bytes[0]);  /* 1 010 011 0 */
  CHECK_EQUAL(0x41, bytes[1]);  /* 0100 0001 */
  CHECK_EQUAL(0x00, bytes[2]);  /* 000 */

  ge_bits_init(&writer, bytes, sizeof(bytes));
  ge_bits_put_se(&writer, 0);   /* 1 */
  ge_bits_put_se(&writer, 1);   /* 010 */
  ge_bits_put_se(&writer, -1);  /* 011 */
  ge_bits_put_se(&writer, 2);   /* 00100 */
  ge_bits_put_se(&writer, -2);  /* 00101 */
  CHECK_EQUAL(17, writer.bits);
  CHECK_EQUAL(0xa6, bytes[0]);  /* 1 010 011 0 */
  CHECK_EQUAL(0x42, bytes[1]);  /* 0100 0010 */
  CHECK_EQUAL(0x80, bytes[2]);  /* 1 */
}

static void test_emulation_prevention(void) {
  uint8_t bytes[16];
  ge_bit_writer writer;
  const uint8_t payload[] = { 0, 0, 1, 0, 0, 0, 0, 3, 0, 0, 4 };
  const uint8_t expected[] = { 0, 0, 3, 1, 0, 0, 3, 0, 0, 3, 3, 0, 0, 4 };

  ge_bits_init(&writer, bytes, sizeof(bytes));
  writer.prevent = 1;
  for (size_t index = 0; index < sizeof(payload); index++) {
    ge_bits_put(&writer, payload[index], 8);
  }
  CHECK_EQUAL(sizeof(expected) * 8, writer.bits);
  CHECK(memcmp(bytes, expected, sizeof(expected)) == 0);
}

/* True when the bytes after the start code never imitate one. */
static int payload_is_clean(const ge_h264_header* header) {
  size_t size = (header->bits + 7) / 8;
  for (size_t index = 4; index + 2 < size; index++) {
    if (header->data[index] == 0 && header->data[index + 1] == 0 && header->data[index + 2] <= 2) {
      return 0;
    }
  }
  return 1;
}

static void test_levels(void) {
  CHECK_EQUAL(30, ge_h264_level(640, 480, 30));
  CHECK_EQUAL(31, ge_h264_level(1280, 720, 30));
  CHECK_EQUAL(32, ge_h264_level(1280, 720, 60));
  CHECK_EQUAL(40, ge_h264_level(1920, 1080, 30));
  CHECK_EQUAL(42, ge_h264_level(1920, 1080, 60));
  CHECK_EQUAL(51, ge_h264_level(3840, 2160, 30));
  CHECK_EQUAL(52, ge_h264_level(4096, 4096, 240));
  CHECK_EQUAL(68, ge_h264_macroblocks(1080));
}

static void test_parameter_sets(void) {
  const uint8_t start_code[] = { 0, 0, 0, 1 };
  ge_h264_stream stream = {
    .width = 1280, .height = 720, .fps = 60, .profile = GE_H264_PROFILE_MAIN, .cabac = 1,
  };
  ge_h264_header sps;
  ge_h264_header pps;

  ge_h264_write_sps(&stream, &sps);
  CHECK(sps.bits % 8 == 0);
  CHECK(sps.bits / 8 < GE_H264_HEADER_CAPACITY);
  CHECK(memcmp(sps.data, start_code, 4) == 0);
  CHECK_EQUAL(0x67, sps.data[4]);
  CHECK_EQUAL(77, sps.data[5]);
  CHECK_EQUAL(0x40, sps.data[6]);
  CHECK_EQUAL(32, sps.data[7]);
  CHECK(payload_is_clean(&sps));
  /* A parameter set ends with its stop bit. */
  CHECK(sps.data[sps.bits / 8 - 1] != 0);

  ge_h264_write_pps(&stream, &pps);
  CHECK(pps.bits % 8 == 0);
  CHECK(memcmp(pps.data, start_code, 4) == 0);
  CHECK_EQUAL(0x68, pps.data[4]);
  /* ue(0) ue(0) cabac=1 0 ue(0) ue(0) ue(0) 0: 1 1 1 0 1 1 1 0 */
  CHECK_EQUAL(0xee, pps.data[5]);
  CHECK(payload_is_clean(&pps));

  /* A size that is not whole macroblocks needs cropping, so the set grows. */
  ge_h264_header cropped;
  stream.height = 1080;
  stream.width = 1920;
  stream.profile = GE_H264_PROFILE_BASELINE;
  ge_h264_write_sps(&stream, &cropped);
  CHECK_EQUAL(66, cropped.data[5]);
  CHECK_EQUAL(0xc0, cropped.data[6]);
  CHECK_EQUAL(42, cropped.data[7]);
  CHECK(payload_is_clean(&cropped));
}

static void test_slice_headers(void) {
  ge_h264_stream stream = {
    .width = 1280, .height = 720, .fps = 60, .profile = GE_H264_PROFILE_MAIN, .cabac = 1,
  };
  ge_h264_slice idr = { .idr = 1, .frame_num = 0, .idr_pic_id = 0 };
  ge_h264_slice inter = { .idr = 0, .frame_num = 5, .idr_pic_id = 0 };
  ge_h264_header header;

  /* IDR: ue(0) ue(7)=0001000 ue(0) frame_num=00000000 ue(0) 0 0 se(0) ue(0) se(0) se(0) */
  ge_h264_write_slice_header(&stream, &idr, &header);
  CHECK_EQUAL(0x65, header.data[4]);
  CHECK_EQUAL(32 + 8 + 24, header.bits);
  CHECK_EQUAL(0x88, header.data[5]);  /* 1 0001000 */
  CHECK_EQUAL(0x80, header.data[6]);  /* 1 0000000 */
  CHECK_EQUAL(0x4f, header.data[7]);  /* 0 1 0 0 1 1 1 1: frame_num end, id, flags, deltas */

  /* P: ue(0) ue(5)=00110 ue(0) frame_num=00000101 0 0 0 ue(0) se(0) ue(0) se(0) se(0) */
  ge_h264_write_slice_header(&stream, &inter, &header);
  CHECK_EQUAL(0x61, header.data[4]);
  CHECK_EQUAL(32 + 8 + 23, header.bits);
  CHECK_EQUAL(0x9a, header.data[5]);  /* 1 00110 1 0 */
  CHECK_EQUAL(0x0a, header.data[6]);  /* 0000101 0: rest of frame_num, first flag */

  /* CAVLC streams carry no cabac_init_idc, so the P header is a bit shorter. */
  stream.cabac = 0;
  ge_h264_write_slice_header(&stream, &inter, &header);
  CHECK_EQUAL(32 + 8 + 22, header.bits);
}

int main(void) {
  test_reference_colours();
  test_greys_carry_no_colour();
  test_nv12_layout();
  test_annex_b_split();
  test_annex_b_edge_cases();
  test_length_prefixed_split();
  test_rtp_single_nal();
  test_rtp_fragmentation();
  test_rtp_boundary_sizes();
  test_rtp_timestamps();
  test_exp_golomb();
  test_emulation_prevention();
  test_levels();
  test_parameter_sets();
  test_slice_headers();
  return check_report("goggles encoder unit tests");
}

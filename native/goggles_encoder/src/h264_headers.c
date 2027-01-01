#include "h264_headers.h"

#include <string.h>

enum {
  NAL_REF_IDC_HIGHEST = 3,
  NAL_TYPE_SLICE = 1,
  NAL_TYPE_IDR = 5,
  NAL_TYPE_SPS = 7,
  NAL_TYPE_PPS = 8,
  SLICE_TYPE_ALL_P = 5,
  SLICE_TYPE_ALL_I = 7,
  CHROMA_CROP_UNIT = 2,           /* cropping counts in chroma samples for 4:2:0 */
  VIDEO_FORMAT_UNSPECIFIED = 5,
  COLOUR_BT709 = 1,
  MAX_MOTION_VECTOR_LOG2 = 15,
  EMULATION_PREVENTION_BYTE = 3,
  EMULATION_ZERO_RUN = 2
};

typedef struct level_limit {
  int level_idc;
  uint32_t macroblocks_per_second;
  uint32_t macroblocks_per_frame;
} level_limit;

/* Table A-1 of the H.264 specification, levels 3 and up. */
static const level_limit LEVELS[] = {
  { 30, 40500, 1620 },   { 31, 108000, 3600 },  { 32, 216000, 5120 },
  { 40, 245760, 8192 },  { 42, 522240, 8704 },  { 50, 589824, 22080 },
  { 51, 983040, 36864 }, { 52, 2073600, 36864 },
};

uint32_t ge_h264_macroblocks(uint32_t pixels) {
  return (pixels + GE_H264_MACROBLOCK_SIZE - 1) / GE_H264_MACROBLOCK_SIZE;
}

int ge_h264_level(uint32_t width, uint32_t height, uint32_t fps) {
  uint32_t per_frame = ge_h264_macroblocks(width) * ge_h264_macroblocks(height);
  uint64_t per_second = (uint64_t) per_frame * fps;
  size_t count = sizeof(LEVELS) / sizeof(LEVELS[0]);
  for (size_t index = 0; index < count; index++) {
    if (per_frame <= LEVELS[index].macroblocks_per_frame &&
        per_second <= LEVELS[index].macroblocks_per_second) {
      return LEVELS[index].level_idc;
    }
  }
  return LEVELS[count - 1].level_idc;
}

void ge_bits_init(ge_bit_writer* writer, uint8_t* data, size_t capacity) {
  memset(data, 0, capacity);
  writer->data = data;
  writer->capacity = capacity;
  writer->bits = 0;
  writer->zero_run = 0;
  writer->prevent = 0;
}

/* Called when a byte has just been completed: if starting the next byte
 * could form a start code, put the prevention byte in between. */
static void finish_byte(ge_bit_writer* writer) {
  size_t index = writer->bits / 8 - 1;
  if (!writer->prevent) {
    return;
  }
  if (writer->zero_run >= EMULATION_ZERO_RUN && writer->data[index] <= EMULATION_PREVENTION_BYTE &&
      index + 1 < writer->capacity) {
    writer->data[index + 1] = writer->data[index];
    writer->data[index] = EMULATION_PREVENTION_BYTE;
    writer->bits += 8;
    writer->zero_run = 0;
    index++;
  }
  writer->zero_run = writer->data[index] == 0 ? writer->zero_run + 1 : 0;
}

static void put_bit(ge_bit_writer* writer, uint32_t bit) {
  size_t index = writer->bits / 8;
  if (index >= writer->capacity) {
    return;
  }
  if (bit) {
    writer->data[index] |= (uint8_t) (0x80u >> (writer->bits % 8));
  }
  writer->bits++;
  if (writer->bits % 8 == 0) {
    finish_byte(writer);
  }
}

void ge_bits_put(ge_bit_writer* writer, uint32_t value, int count) {
  for (int shift = count - 1; shift >= 0; shift--) {
    put_bit(writer, (value >> shift) & 1u);
  }
}

void ge_bits_put_ue(ge_bit_writer* writer, uint32_t value) {
  uint64_t code = (uint64_t) value + 1;
  int length = 0;
  while ((code >> length) > 1) {
    length++;
  }
  ge_bits_put(writer, 0, length);
  for (int shift = length; shift >= 0; shift--) {
    put_bit(writer, (uint32_t) ((code >> shift) & 1u));
  }
}

void ge_bits_put_se(ge_bit_writer* writer, int32_t value) {
  uint32_t mapped = value > 0 ? (uint32_t) value * 2 - 1 : (uint32_t) (-(int64_t) value) * 2;
  ge_bits_put_ue(writer, mapped);
}

/* Start code and NAL header; emulation prevention applies from there on. */
static void begin_nal(ge_bit_writer* writer, ge_h264_header* header, int ref_idc, int type) {
  ge_bits_init(writer, header->data, sizeof(header->data));
  ge_bits_put(writer, 1, 32);
  ge_bits_put(writer, 0, 1);
  ge_bits_put(writer, (uint32_t) ref_idc, 2);
  ge_bits_put(writer, (uint32_t) type, 5);
  writer->prevent = 1;
  writer->zero_run = 0;
}

/* Stop bit and zero padding that close a parameter set. */
static void end_parameter_set(ge_bit_writer* writer, ge_h264_header* header) {
  put_bit(writer, 1);
  while (writer->bits % 8 != 0) {
    put_bit(writer, 0);
  }
  header->bits = writer->bits;
}

static void write_vui(ge_bit_writer* writer, const ge_h264_stream* stream) {
  ge_bits_put(writer, 0, 1);                         /* aspect_ratio_info_present_flag */
  ge_bits_put(writer, 0, 1);                         /* overscan_info_present_flag */
  ge_bits_put(writer, 1, 1);                         /* video_signal_type_present_flag */
  ge_bits_put(writer, VIDEO_FORMAT_UNSPECIFIED, 3);
  ge_bits_put(writer, 0, 1);                         /* video_full_range_flag */
  ge_bits_put(writer, 1, 1);                         /* colour_description_present_flag */
  ge_bits_put(writer, COLOUR_BT709, 8);              /* colour_primaries */
  ge_bits_put(writer, COLOUR_BT709, 8);              /* transfer_characteristics */
  ge_bits_put(writer, COLOUR_BT709, 8);              /* matrix_coefficients */
  ge_bits_put(writer, 0, 1);                         /* chroma_loc_info_present_flag */
  ge_bits_put(writer, 1, 1);                         /* timing_info_present_flag */
  ge_bits_put(writer, 1, 32);                        /* num_units_in_tick */
  ge_bits_put(writer, stream->fps * 2, 32);          /* time_scale, in field rate */
  ge_bits_put(writer, 0, 1);                         /* fixed_frame_rate_flag */
  ge_bits_put(writer, 0, 1);                         /* nal_hrd_parameters_present_flag */
  ge_bits_put(writer, 0, 1);                         /* vcl_hrd_parameters_present_flag */
  ge_bits_put(writer, 0, 1);                         /* pic_struct_present_flag */
  ge_bits_put(writer, 1, 1);                         /* bitstream_restriction_flag */
  ge_bits_put(writer, 1, 1);                         /* motion_vectors_over_pic_boundaries_flag */
  ge_bits_put_ue(writer, 0);                         /* max_bytes_per_pic_denom */
  ge_bits_put_ue(writer, 0);                         /* max_bits_per_mb_denom */
  ge_bits_put_ue(writer, MAX_MOTION_VECTOR_LOG2);    /* log2_max_mv_length_horizontal */
  ge_bits_put_ue(writer, MAX_MOTION_VECTOR_LOG2);    /* log2_max_mv_length_vertical */
  ge_bits_put_ue(writer, 0);                         /* max_num_reorder_frames */
  ge_bits_put_ue(writer, 1);                         /* max_dec_frame_buffering */
}

void ge_h264_write_sps(const ge_h264_stream* stream, ge_h264_header* header) {
  ge_bit_writer writer;
  uint32_t width_mbs = ge_h264_macroblocks(stream->width);
  uint32_t height_mbs = ge_h264_macroblocks(stream->height);
  uint32_t crop_right = (width_mbs * GE_H264_MACROBLOCK_SIZE - stream->width) / CHROMA_CROP_UNIT;
  uint32_t crop_bottom = (height_mbs * GE_H264_MACROBLOCK_SIZE - stream->height) / CHROMA_CROP_UNIT;
  int baseline = stream->profile == GE_H264_PROFILE_BASELINE;

  begin_nal(&writer, header, NAL_REF_IDC_HIGHEST, NAL_TYPE_SPS);
  ge_bits_put(&writer, (uint32_t) stream->profile, 8);
  ge_bits_put(&writer, baseline ? 1 : 0, 1);         /* constraint_set0_flag */
  ge_bits_put(&writer, 1, 1);                        /* constraint_set1_flag */
  ge_bits_put(&writer, 0, 6);                        /* constraint_set2..5, reserved */
  ge_bits_put(&writer, (uint32_t) ge_h264_level(stream->width, stream->height, stream->fps), 8);
  ge_bits_put_ue(&writer, 0);                        /* seq_parameter_set_id */
  ge_bits_put_ue(&writer, GE_H264_LOG2_MAX_FRAME_NUM - 4);
  ge_bits_put_ue(&writer, 2);                        /* pic_order_cnt_type */
  ge_bits_put_ue(&writer, 1);                        /* max_num_ref_frames */
  ge_bits_put(&writer, 0, 1);                        /* gaps_in_frame_num_value_allowed_flag */
  ge_bits_put_ue(&writer, width_mbs - 1);
  ge_bits_put_ue(&writer, height_mbs - 1);
  ge_bits_put(&writer, 1, 1);                        /* frame_mbs_only_flag */
  ge_bits_put(&writer, 1, 1);                        /* direct_8x8_inference_flag */
  if (crop_right > 0 || crop_bottom > 0) {
    ge_bits_put(&writer, 1, 1);                      /* frame_cropping_flag */
    ge_bits_put_ue(&writer, 0);
    ge_bits_put_ue(&writer, crop_right);
    ge_bits_put_ue(&writer, 0);
    ge_bits_put_ue(&writer, crop_bottom);
  } else {
    ge_bits_put(&writer, 0, 1);
  }
  ge_bits_put(&writer, 1, 1);                        /* vui_parameters_present_flag */
  write_vui(&writer, stream);
  end_parameter_set(&writer, header);
}

void ge_h264_write_pps(const ge_h264_stream* stream, ge_h264_header* header) {
  ge_bit_writer writer;
  begin_nal(&writer, header, NAL_REF_IDC_HIGHEST, NAL_TYPE_PPS);
  ge_bits_put_ue(&writer, 0);                        /* pic_parameter_set_id */
  ge_bits_put_ue(&writer, 0);                        /* seq_parameter_set_id */
  ge_bits_put(&writer, stream->cabac ? 1 : 0, 1);    /* entropy_coding_mode_flag */
  ge_bits_put(&writer, 0, 1);                        /* bottom_field_pic_order_in_frame_present */
  ge_bits_put_ue(&writer, 0);                        /* num_slice_groups_minus1 */
  ge_bits_put_ue(&writer, 0);                        /* num_ref_idx_l0_default_active_minus1 */
  ge_bits_put_ue(&writer, 0);                        /* num_ref_idx_l1_default_active_minus1 */
  ge_bits_put(&writer, 0, 1);                        /* weighted_pred_flag */
  ge_bits_put(&writer, 0, 2);                        /* weighted_bipred_idc */
  ge_bits_put_se(&writer, GE_H264_INITIAL_QP - 26);  /* pic_init_qp_minus26 */
  ge_bits_put_se(&writer, 0);                        /* pic_init_qs_minus26 */
  ge_bits_put_se(&writer, 0);                        /* chroma_qp_index_offset */
  ge_bits_put(&writer, 1, 1);                        /* deblocking_filter_control_present_flag */
  ge_bits_put(&writer, 0, 1);                        /* constrained_intra_pred_flag */
  ge_bits_put(&writer, 0, 1);                        /* redundant_pic_cnt_present_flag */
  end_parameter_set(&writer, header);
}

void ge_h264_write_slice_header(const ge_h264_stream* stream, const ge_h264_slice* slice,
                                ge_h264_header* header) {
  ge_bit_writer writer;
  begin_nal(&writer, header, NAL_REF_IDC_HIGHEST, slice->idr ? NAL_TYPE_IDR : NAL_TYPE_SLICE);
  ge_bits_put_ue(&writer, 0);                        /* first_mb_in_slice */
  ge_bits_put_ue(&writer, slice->idr ? SLICE_TYPE_ALL_I : SLICE_TYPE_ALL_P);
  ge_bits_put_ue(&writer, 0);                        /* pic_parameter_set_id */
  ge_bits_put(&writer, slice->frame_num & ((1u << GE_H264_LOG2_MAX_FRAME_NUM) - 1),
              GE_H264_LOG2_MAX_FRAME_NUM);
  if (slice->idr) {
    ge_bits_put_ue(&writer, slice->idr_pic_id);
    ge_bits_put(&writer, 0, 1);                      /* no_output_of_prior_pics_flag */
    ge_bits_put(&writer, 0, 1);                      /* long_term_reference_flag */
  } else {
    ge_bits_put(&writer, 0, 1);                      /* num_ref_idx_active_override_flag */
    ge_bits_put(&writer, 0, 1);                      /* ref_pic_list_modification_flag_l0 */
    ge_bits_put(&writer, 0, 1);                      /* adaptive_ref_pic_marking_mode_flag */
    if (stream->cabac) {
      ge_bits_put_ue(&writer, 0);                    /* cabac_init_idc */
    }
  }
  ge_bits_put_se(&writer, 0);                        /* slice_qp_delta */
  ge_bits_put_ue(&writer, 0);                        /* disable_deblocking_filter_idc */
  ge_bits_put_se(&writer, 0);                        /* slice_alpha_c0_offset_div2 */
  ge_bits_put_se(&writer, 0);                        /* slice_beta_offset_div2 */
  header->bits = writer.bits;
}

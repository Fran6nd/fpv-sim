/* Linux: hardware H.264 through VAAPI (libva), on the first DRM render node
 * whose driver offers an H.264 encoder. The hardware produces slice data;
 * the parameter sets and slice headers come from h264_headers.c. */
#include "backend.h"

#include "h264_headers.h"
#include "platform.h"

#include <va/va.h>
#include <va/va_drm.h>

#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum {
  FIRST_RENDER_NODE = 128,
  RENDER_NODE_COUNT = 8,
  RENDER_NODE_PATH_SIZE = 32,
  KEYFRAME_INTERVAL_SECONDS = 1,
  RECONSTRUCTED_SURFACES = 2,     /* the picture being coded and its reference */
  SURFACE_COUNT = RECONSTRUCTED_SURFACES + 1,
  INPUT_SURFACE = RECONSTRUCTED_SURFACES,
  MAX_FRAME_BUFFERS = 12,
  MAX_ENTRYPOINTS = 16,
  RATE_CONTROL_WINDOW_MS = 1000,
  CBR_TARGET_PERCENTAGE = 100,
  VBR_TARGET_PERCENTAGE = 80,
  HRD_INITIAL_FULLNESS_NUMERATOR = 3,
  HRD_INITIAL_FULLNESS_DENOMINATOR = 4,
  SLICE_TYPE_P = 0,
  SLICE_TYPE_I = 2,
  REFERENCE_LIST_SIZE = 32,
  DECODED_PICTURE_BUFFER_SIZE = 16,
  IDR_PIC_ID_COUNT = 65536,       /* idr_pic_id wraps within 16 bits */
  INITIAL_NAL_CAPACITY = 16
};

struct ge_backend {
  ge_backend_config config;
  ge_access_unit_sink sink;
  void* user;

  int device;
  VADisplay display;
  int display_ready;
  VAConfigID va_config;
  VAContextID context;
  VASurfaceID surfaces[SURFACE_COUNT];
  int surface_count;
  VABufferID coded;
  uint32_t padded_width;
  uint32_t padded_height;

  ge_h264_stream stream;
  uint32_t rate_control;      /* VA_RC_CBR, VA_RC_VBR or VA_RC_CQP */
  uint32_t packed_headers;    /* VA_ENC_PACKED_HEADER_* the driver expects from us */

  uint64_t frame_index;       /* frames submitted */
  uint32_t frame_num;         /* reference frames since the last IDR */
  uint32_t idr_count;
  int current;                /* index of the reconstructed surface being written */

  uint8_t* coded_copy;
  size_t coded_capacity;
  ge_nal* nals;
  size_t nal_capacity;
};

const char* ge_backend_name(void) {
  return "vaapi";
}

static int reserve_nals(ge_backend* backend, size_t count) {
  if (count <= backend->nal_capacity) {
    return 1;
  }
  ge_nal* grown = realloc(backend->nals, count * sizeof(*grown));
  if (!grown) {
    return 0;
  }
  backend->nals = grown;
  backend->nal_capacity = count;
  return 1;
}

static int has_encoder(VADisplay display, VAProfile profile, VAEntrypoint* chosen) {
  VAEntrypoint entrypoints[MAX_ENTRYPOINTS];
  int count = 0;
  if (vaMaxNumEntrypoints(display) > MAX_ENTRYPOINTS ||
      vaQueryConfigEntrypoints(display, profile, entrypoints, &count) != VA_STATUS_SUCCESS) {
    return 0;
  }
  int low_power = 0;
  for (int index = 0; index < count; index++) {
    if (entrypoints[index] == VAEntrypointEncSlice) {
      *chosen = VAEntrypointEncSlice;
      return 1;
    }
    low_power |= entrypoints[index] == VAEntrypointEncSliceLP;
  }
  if (low_power) {
    *chosen = VAEntrypointEncSliceLP;
  }
  return low_power;
}

/* Opens the first render node whose driver can encode H.264, preferring the
 * main profile. Leaves device/display set on success. */
static int open_display(ge_backend* backend, VAProfile* profile, VAEntrypoint* entrypoint) {
  for (int node = 0; node < RENDER_NODE_COUNT; node++) {
    char path[RENDER_NODE_PATH_SIZE];
    snprintf(path, sizeof(path), "/dev/dri/renderD%d", FIRST_RENDER_NODE + node);
    int device = open(path, O_RDWR);
    if (device < 0) {
      continue;
    }
    VADisplay display = vaGetDisplayDRM(device);
    int major = 0;
    int minor = 0;
    if (display && vaInitialize(display, &major, &minor) == VA_STATUS_SUCCESS) {
      int main_profile = has_encoder(display, VAProfileH264Main, entrypoint);
      if (main_profile || has_encoder(display, VAProfileH264ConstrainedBaseline, entrypoint)) {
        *profile = main_profile ? VAProfileH264Main : VAProfileH264ConstrainedBaseline;
        backend->device = device;
        backend->display = display;
        backend->display_ready = 1;
        return 1;
      }
      vaTerminate(display);
    }
    close(device);
  }
  return 0;
}

static uint32_t pick_rate_control(uint32_t supported) {
  if (supported & VA_RC_CBR) {
    return VA_RC_CBR;
  }
  return (supported & VA_RC_VBR) ? VA_RC_VBR : VA_RC_CQP;
}

static VAStatus create_config(ge_backend* backend, VAProfile profile, VAEntrypoint entrypoint) {
  VAConfigAttrib query[] = {
    { .type = VAConfigAttribRTFormat },
    { .type = VAConfigAttribRateControl },
    { .type = VAConfigAttribEncPackedHeaders },
  };
  VAStatus status = vaGetConfigAttributes(backend->display, profile, entrypoint, query, 3);
  if (status != VA_STATUS_SUCCESS) {
    return status;
  }
  if (!(query[0].value & VA_RT_FORMAT_YUV420)) {
    return VA_STATUS_ERROR_UNSUPPORTED_RT_FORMAT;
  }
  backend->rate_control = query[1].value == VA_ATTRIB_NOT_SUPPORTED
    ? VA_RC_CQP : pick_rate_control(query[1].value);
  backend->packed_headers = query[2].value == VA_ATTRIB_NOT_SUPPORTED ? 0
    : query[2].value & (VA_ENC_PACKED_HEADER_SEQUENCE | VA_ENC_PACKED_HEADER_PICTURE |
                        VA_ENC_PACKED_HEADER_SLICE);

  VAConfigAttrib chosen[3] = {
    { .type = VAConfigAttribRTFormat, .value = VA_RT_FORMAT_YUV420 },
    { .type = VAConfigAttribRateControl, .value = backend->rate_control },
    { .type = VAConfigAttribEncPackedHeaders, .value = backend->packed_headers },
  };
  int count = query[2].value == VA_ATTRIB_NOT_SUPPORTED ? 2 : 3;
  return vaCreateConfig(backend->display, profile, entrypoint, chosen, count, &backend->va_config);
}

static VAStatus create_surfaces(ge_backend* backend) {
  VASurfaceAttrib format = {
    .type = VASurfaceAttribPixelFormat,
    .flags = VA_SURFACE_ATTRIB_SETTABLE,
    .value = { .type = VAGenericValueTypeInteger, .value = { .i = VA_FOURCC_NV12 } },
  };
  VAStatus status = vaCreateSurfaces(backend->display, VA_RT_FORMAT_YUV420, backend->padded_width,
                                     backend->padded_height, backend->surfaces, SURFACE_COUNT,
                                     &format, 1);
  if (status == VA_STATUS_SUCCESS) {
    backend->surface_count = SURFACE_COUNT;
  }
  return status;
}

static ge_backend* open_failed(ge_backend* backend, const char* step, VAStatus status, char* error,
                               size_t error_size) {
  ge_set_error(error, error_size, "VAAPI: %s (%s)", step, vaErrorStr(status));
  ge_backend_close(backend);
  return NULL;
}

ge_backend* ge_backend_open(const ge_backend_config* config, ge_access_unit_sink sink, void* user,
                            char* error, size_t error_size) {
  ge_backend* backend = calloc(1, sizeof(*backend));
  if (!backend) {
    ge_set_error(error, error_size, "out of memory");
    return NULL;
  }
  backend->config = *config;
  backend->sink = sink;
  backend->user = user;
  backend->device = -1;
  backend->va_config = VA_INVALID_ID;
  backend->context = VA_INVALID_ID;
  backend->coded = VA_INVALID_ID;
  if (!reserve_nals(backend, INITIAL_NAL_CAPACITY)) {
    ge_set_error(error, error_size, "out of memory");
    ge_backend_close(backend);
    return NULL;
  }
  backend->padded_width = ge_h264_macroblocks(config->width) * GE_H264_MACROBLOCK_SIZE;
  backend->padded_height = ge_h264_macroblocks(config->height) * GE_H264_MACROBLOCK_SIZE;

  VAProfile profile = VAProfileNone;
  VAEntrypoint entrypoint = VAEntrypointEncSlice;
  if (!open_display(backend, &profile, &entrypoint)) {
    ge_set_error(error, error_size,
                 "VAAPI: no graphics device under /dev/dri offers an H.264 encoder");
    ge_backend_close(backend);
    return NULL;
  }
  backend->stream.width = config->width;
  backend->stream.height = config->height;
  backend->stream.fps = config->fps;
  backend->stream.profile =
    profile == VAProfileH264Main ? GE_H264_PROFILE_MAIN : GE_H264_PROFILE_BASELINE;
  backend->stream.cabac = profile == VAProfileH264Main;

  VAStatus status = create_config(backend, profile, entrypoint);
  if (status != VA_STATUS_SUCCESS) {
    return open_failed(backend, "the encoder rejected the configuration", status, error,
                       error_size);
  }
  status = create_surfaces(backend);
  if (status != VA_STATUS_SUCCESS) {
    return open_failed(backend, "cannot create frame surfaces", status, error, error_size);
  }
  status = vaCreateContext(backend->display, backend->va_config, (int) backend->padded_width,
                           (int) backend->padded_height, VA_PROGRESSIVE, backend->surfaces,
                           SURFACE_COUNT, &backend->context);
  if (status != VA_STATUS_SUCCESS) {
    return open_failed(backend, "cannot create the encoder", status, error, error_size);
  }
  /* An uncompressed frame's size is a safe upper bound for a coded one. */
  status = vaCreateBuffer(backend->display, backend->context, VAEncCodedBufferType,
                          backend->padded_width * backend->padded_height * 3 / 2, 1, NULL,
                          &backend->coded);
  if (status != VA_STATUS_SUCCESS) {
    return open_failed(backend, "cannot create the output buffer", status, error, error_size);
  }
  return backend;
}

/* Copies one plane into a surface, repeating the last sample group and the
 * last row into the padding that rounds the picture up to whole macroblocks.
 * `group` is the bytes per sample position: 1 for luma, 2 for CbCr pairs. */
static void copy_plane(uint8_t* target, size_t pitch, const uint8_t* source, size_t width,
                       size_t rows, size_t padded_width, size_t padded_rows, size_t group) {
  for (size_t row = 0; row < padded_rows; row++) {
    const uint8_t* from = source + (row < rows ? row : rows - 1) * width;
    uint8_t* to = target + row * pitch;
    memcpy(to, from, width);
    for (size_t column = width; column < padded_width; column++) {
      to[column] = from[width - group + (column - width) % group];
    }
  }
}

static void fill_image(ge_backend* backend, const VAImage* image, uint8_t* pixels,
                       const ge_nv12_frame* frame) {
  copy_plane(pixels + image->offsets[0], image->pitches[0], frame->y, backend->config.width,
             backend->config.height, backend->padded_width, backend->padded_height, 1);
  copy_plane(pixels + image->offsets[1], image->pitches[1], frame->cbcr, backend->config.width,
             backend->config.height / 2, backend->padded_width, backend->padded_height / 2, 2);
}

/* Writes the frame into the input surface through the driver's own view of
 * it. Drivers that cannot expose a surface that way report an error, and the
 * caller falls back to upload_by_copy. */
static VAStatus upload_direct(ge_backend* backend, const ge_nv12_frame* frame) {
  VAImage image;
  void* pixels = NULL;
  VAStatus status = vaDeriveImage(backend->display, backend->surfaces[INPUT_SURFACE], &image);
  if (status != VA_STATUS_SUCCESS) {
    return status;
  }
  if (image.format.fourcc != VA_FOURCC_NV12) {
    vaDestroyImage(backend->display, image.image_id);
    return VA_STATUS_ERROR_UNSUPPORTED_RT_FORMAT;
  }
  status = vaMapBuffer(backend->display, image.buf, &pixels);
  if (status == VA_STATUS_SUCCESS) {
    fill_image(backend, &image, pixels, frame);
    status = vaUnmapBuffer(backend->display, image.buf);
  }
  vaDestroyImage(backend->display, image.image_id);
  return status;
}

static VAStatus upload_by_copy(ge_backend* backend, const ge_nv12_frame* frame) {
  VAImageFormat format = {
    .fourcc = VA_FOURCC_NV12, .byte_order = VA_LSB_FIRST, .bits_per_pixel = 12,
  };
  VAImage image;
  void* pixels = NULL;
  VAStatus status = vaCreateImage(backend->display, &format, (int) backend->padded_width,
                                  (int) backend->padded_height, &image);
  if (status != VA_STATUS_SUCCESS) {
    return status;
  }
  status = vaMapBuffer(backend->display, image.buf, &pixels);
  if (status == VA_STATUS_SUCCESS) {
    fill_image(backend, &image, pixels, frame);
    status = vaUnmapBuffer(backend->display, image.buf);
  }
  if (status == VA_STATUS_SUCCESS) {
    status = vaPutImage(backend->display, backend->surfaces[INPUT_SURFACE], image.image_id, 0, 0,
                        backend->padded_width, backend->padded_height, 0, 0,
                        backend->padded_width, backend->padded_height);
  }
  vaDestroyImage(backend->display, image.image_id);
  return status;
}

/* The buffers that make up one picture's submission. */
typedef struct frame_buffers {
  VABufferID ids[MAX_FRAME_BUFFERS];
  int count;
  VAStatus status;
} frame_buffers;

static void add_buffer(ge_backend* backend, frame_buffers* buffers, VABufferType type,
                       size_t size, void* data) {
  if (buffers->status != VA_STATUS_SUCCESS) {
    return;
  }
  if (buffers->count >= MAX_FRAME_BUFFERS) {
    buffers->status = VA_STATUS_ERROR_ALLOCATION_FAILED;
    return;
  }
  buffers->status = vaCreateBuffer(backend->display, backend->context, type, (unsigned int) size,
                                   1, data, &buffers->ids[buffers->count]);
  if (buffers->status == VA_STATUS_SUCCESS) {
    buffers->count++;
  }
}

static void add_sequence(ge_backend* backend, frame_buffers* buffers) {
  uint32_t width_mbs = backend->padded_width / GE_H264_MACROBLOCK_SIZE;
  uint32_t height_mbs = backend->padded_height / GE_H264_MACROBLOCK_SIZE;
  uint32_t interval = backend->config.fps * KEYFRAME_INTERVAL_SECONDS;
  VAEncSequenceParameterBufferH264 sequence = {
    .seq_parameter_set_id = 0,
    .level_idc = (uint8_t) ge_h264_level(backend->config.width, backend->config.height,
                                         backend->config.fps),
    .intra_period = interval,
    .intra_idr_period = interval,
    .ip_period = 1,
    .bits_per_second = backend->config.bitrate_bps,
    .max_num_ref_frames = 1,
    .picture_width_in_mbs = (uint16_t) width_mbs,
    .picture_height_in_mbs = (uint16_t) height_mbs,
    .frame_cropping_flag = backend->padded_width != backend->config.width ||
                           backend->padded_height != backend->config.height,
    .frame_crop_right_offset = (backend->padded_width - backend->config.width) / 2,
    .frame_crop_bottom_offset = (backend->padded_height - backend->config.height) / 2,
    .vui_parameters_present_flag = 1,
    .num_units_in_tick = 1,
    .time_scale = backend->config.fps * 2,
  };
  sequence.seq_fields.bits.chroma_format_idc = 1;
  sequence.seq_fields.bits.frame_mbs_only_flag = 1;
  sequence.seq_fields.bits.direct_8x8_inference_flag = 1;
  sequence.seq_fields.bits.log2_max_frame_num_minus4 = GE_H264_LOG2_MAX_FRAME_NUM - 4;
  sequence.seq_fields.bits.pic_order_cnt_type = 2;
  sequence.vui_fields.bits.timing_info_present_flag = 1;
  sequence.vui_fields.bits.bitstream_restriction_flag = 1;
  sequence.vui_fields.bits.log2_max_mv_length_horizontal = 15;
  sequence.vui_fields.bits.log2_max_mv_length_vertical = 15;
  add_buffer(backend, buffers, VAEncSequenceParameterBufferType, sizeof(sequence), &sequence);
}

/* Adds one "miscellaneous" parameter: a small header naming the kind,
 * followed by that kind's structure. */
static void add_misc(ge_backend* backend, frame_buffers* buffers, VAEncMiscParameterType type,
                     const void* payload, size_t payload_size) {
  void* mapped = NULL;
  add_buffer(backend, buffers, VAEncMiscParameterBufferType,
             sizeof(VAEncMiscParameterBuffer) + payload_size, NULL);
  if (buffers->status != VA_STATUS_SUCCESS) {
    return;
  }
  VABufferID id = buffers->ids[buffers->count - 1];
  buffers->status = vaMapBuffer(backend->display, id, &mapped);
  if (buffers->status != VA_STATUS_SUCCESS) {
    return;
  }
  VAEncMiscParameterBuffer* misc = mapped;
  misc->type = type;
  memcpy(misc->data, payload, payload_size);
  buffers->status = vaUnmapBuffer(backend->display, id);
}

static void add_rate_control(ge_backend* backend, frame_buffers* buffers) {
  if (backend->rate_control == VA_RC_CQP) {
    return;
  }
  uint32_t bitrate = backend->config.bitrate_bps;
  VAEncMiscParameterRateControl rate = {
    .bits_per_second = bitrate,
    .target_percentage = backend->rate_control == VA_RC_CBR ? CBR_TARGET_PERCENTAGE
                                                            : VBR_TARGET_PERCENTAGE,
    .window_size = RATE_CONTROL_WINDOW_MS,
  };
  VAEncMiscParameterHRD hrd = {
    .initial_buffer_fullness =
      bitrate / HRD_INITIAL_FULLNESS_DENOMINATOR * HRD_INITIAL_FULLNESS_NUMERATOR,
    .buffer_size = bitrate,
  };
  VAEncMiscParameterFrameRate frame_rate = { .framerate = backend->config.fps };
  add_misc(backend, buffers, VAEncMiscParameterTypeRateControl, &rate, sizeof(rate));
  add_misc(backend, buffers, VAEncMiscParameterTypeHRD, &hrd, sizeof(hrd));
  add_misc(backend, buffers, VAEncMiscParameterTypeFrameRate, &frame_rate, sizeof(frame_rate));
}

static void add_packed_header(ge_backend* backend, frame_buffers* buffers, uint32_t type,
                              ge_h264_header* header) {
  VAEncPackedHeaderParameterBuffer parameters = {
    .type = type,
    .bit_length = (uint32_t) header->bits,
    .has_emulation_bytes = 1,
  };
  add_buffer(backend, buffers, VAEncPackedHeaderParameterBufferType, sizeof(parameters),
             &parameters);
  add_buffer(backend, buffers, VAEncPackedHeaderDataBufferType, (header->bits + 7) / 8,
             header->data);
}

static void invalidate(VAPictureH264* pictures, size_t count) {
  for (size_t index = 0; index < count; index++) {
    pictures[index].picture_id = VA_INVALID_SURFACE;
    pictures[index].flags = VA_PICTURE_H264_INVALID;
  }
}

static VAPictureH264 reference_picture(const ge_backend* backend) {
  uint32_t previous = backend->frame_num - 1;
  VAPictureH264 picture = {
    .picture_id = backend->surfaces[1 - backend->current],
    .frame_idx = previous,
    .flags = VA_PICTURE_H264_SHORT_TERM_REFERENCE,
    .TopFieldOrderCnt = (int32_t) (previous * 2),
    .BottomFieldOrderCnt = (int32_t) (previous * 2),
  };
  return picture;
}

static void add_picture(ge_backend* backend, frame_buffers* buffers, int idr) {
  VAEncPictureParameterBufferH264 picture = {
    .CurrPic = {
      .picture_id = backend->surfaces[backend->current],
      .frame_idx = backend->frame_num,
      .TopFieldOrderCnt = (int32_t) (backend->frame_num * 2),
      .BottomFieldOrderCnt = (int32_t) (backend->frame_num * 2),
    },
    .coded_buf = backend->coded,
    .frame_num = (uint16_t) backend->frame_num,
    .pic_init_qp = GE_H264_INITIAL_QP,
  };
  invalidate(picture.ReferenceFrames, DECODED_PICTURE_BUFFER_SIZE);
  if (!idr) {
    picture.ReferenceFrames[0] = reference_picture(backend);
  }
  picture.pic_fields.bits.idr_pic_flag = idr ? 1 : 0;
  picture.pic_fields.bits.reference_pic_flag = 1;
  picture.pic_fields.bits.entropy_coding_mode_flag = backend->stream.cabac ? 1 : 0;
  picture.pic_fields.bits.deblocking_filter_control_present_flag = 1;
  add_buffer(backend, buffers, VAEncPictureParameterBufferType, sizeof(picture), &picture);
}

static void add_slice(ge_backend* backend, frame_buffers* buffers, int idr) {
  VAEncSliceParameterBufferH264 slice = {
    .macroblock_address = 0,
    .num_macroblocks = backend->padded_width / GE_H264_MACROBLOCK_SIZE *
                       (backend->padded_height / GE_H264_MACROBLOCK_SIZE),
    .macroblock_info = VA_INVALID_ID,
    .slice_type = idr ? SLICE_TYPE_I : SLICE_TYPE_P,
    .idr_pic_id = (uint16_t) backend->idr_count,
  };
  invalidate(slice.RefPicList0, REFERENCE_LIST_SIZE);
  invalidate(slice.RefPicList1, REFERENCE_LIST_SIZE);
  if (!idr) {
    slice.RefPicList0[0] = reference_picture(backend);
  }
  add_buffer(backend, buffers, VAEncSliceParameterBufferType, sizeof(slice), &slice);
}

static void add_headers(ge_backend* backend, frame_buffers* buffers, int idr) {
  ge_h264_header header;
  if (idr && (backend->packed_headers & VA_ENC_PACKED_HEADER_SEQUENCE)) {
    ge_h264_write_sps(&backend->stream, &header);
    add_packed_header(backend, buffers, VAEncPackedHeaderSequence, &header);
  }
  if (idr && (backend->packed_headers & VA_ENC_PACKED_HEADER_PICTURE)) {
    ge_h264_write_pps(&backend->stream, &header);
    add_packed_header(backend, buffers, VAEncPackedHeaderPicture, &header);
  }
  if (backend->packed_headers & VA_ENC_PACKED_HEADER_SLICE) {
    ge_h264_slice slice = {
      .idr = idr, .frame_num = backend->frame_num, .idr_pic_id = backend->idr_count,
    };
    ge_h264_write_slice_header(&backend->stream, &slice, &header);
    add_packed_header(backend, buffers, VAEncPackedHeaderSlice, &header);
  }
}

static VAStatus submit_picture(ge_backend* backend, int idr) {
  frame_buffers buffers = { .count = 0, .status = VA_STATUS_SUCCESS };
  if (idr) {
    add_sequence(backend, &buffers);
    add_rate_control(backend, &buffers);
  }
  add_picture(backend, &buffers, idr);
  add_headers(backend, &buffers, idr);
  add_slice(backend, &buffers, idr);

  VAStatus status = buffers.status;
  if (status == VA_STATUS_SUCCESS) {
    status = vaBeginPicture(backend->display, backend->context, backend->surfaces[INPUT_SURFACE]);
  }
  if (status == VA_STATUS_SUCCESS) {
    status = vaRenderPicture(backend->display, backend->context, buffers.ids, buffers.count);
    VAStatus ended = vaEndPicture(backend->display, backend->context);
    if (status == VA_STATUS_SUCCESS) {
      status = ended;
    }
  }
  if (status == VA_STATUS_SUCCESS) {
    status = vaSyncSurface(backend->display, backend->surfaces[INPUT_SURFACE]);
  }
  for (int index = 0; index < buffers.count; index++) {
    vaDestroyBuffer(backend->display, buffers.ids[index]);
  }
  return status;
}

/* Gathers the coded segments into one contiguous Annex B picture. Returns
 * its size, or 0 when the picture is unusable. */
static size_t copy_coded(ge_backend* backend, const VACodedBufferSegment* first) {
  size_t total = 0;
  for (const VACodedBufferSegment* segment = first; segment; segment = segment->next) {
    if (segment->status & VA_CODED_BUF_STATUS_SLICE_OVERFLOW_MASK) {
      return 0;
    }
    total += segment->size;
  }
  if (total > backend->coded_capacity) {
    uint8_t* grown = realloc(backend->coded_copy, total);
    if (!grown) {
      return 0;
    }
    backend->coded_copy = grown;
    backend->coded_capacity = total;
  }
  size_t offset = 0;
  for (const VACodedBufferSegment* segment = first; segment; segment = segment->next) {
    memcpy(backend->coded_copy + offset, segment->buf, segment->size);
    offset += segment->size;
  }
  return total;
}

static VAStatus deliver(ge_backend* backend, double timestamp_seconds) {
  void* mapped = NULL;
  VAStatus status = vaMapBuffer(backend->display, backend->coded, &mapped);
  if (status != VA_STATUS_SUCCESS) {
    return status;
  }
  size_t size = copy_coded(backend, mapped);
  status = vaUnmapBuffer(backend->display, backend->coded);

  size_t units = ge_split_annex_b(backend->coded_copy, size, NULL, 0);
  if (units > 0 && reserve_nals(backend, units)) {
    ge_split_annex_b(backend->coded_copy, size, backend->nals, units);
    backend->sink(backend->user, backend->nals, units, timestamp_seconds);
  }
  return status;
}

int ge_backend_encode(ge_backend* backend, const ge_nv12_frame* frame, double timestamp_seconds,
                      char* error, size_t error_size) {
  uint32_t interval = backend->config.fps * KEYFRAME_INTERVAL_SECONDS;
  int idr = backend->frame_index % interval == 0;
  if (idr) {
    backend->frame_num = 0;
  }

  VAStatus status = upload_direct(backend, frame);
  if (status != VA_STATUS_SUCCESS) {
    status = upload_by_copy(backend, frame);
  }
  if (status == VA_STATUS_SUCCESS) {
    status = submit_picture(backend, idr);
  }
  if (status == VA_STATUS_SUCCESS) {
    status = deliver(backend, timestamp_seconds);
  }
  if (status != VA_STATUS_SUCCESS) {
    /* Restart from a keyframe: the reference picture may be unusable. */
    backend->frame_index = 0;
    ge_set_error(error, error_size, "VAAPI failed to encode a frame (%s)", vaErrorStr(status));
    return 0;
  }

  backend->frame_index++;
  backend->frame_num++;
  backend->idr_count = (backend->idr_count + (idr ? 1u : 0u)) % IDR_PIC_ID_COUNT;
  backend->current = 1 - backend->current;
  return 1;
}

void ge_backend_close(ge_backend* backend) {
  if (!backend) {
    return;
  }
  if (backend->display_ready) {
    if (backend->coded != VA_INVALID_ID) {
      vaDestroyBuffer(backend->display, backend->coded);
    }
    if (backend->context != VA_INVALID_ID) {
      vaDestroyContext(backend->display, backend->context);
    }
    if (backend->surface_count > 0) {
      vaDestroySurfaces(backend->display, backend->surfaces, backend->surface_count);
    }
    if (backend->va_config != VA_INVALID_ID) {
      vaDestroyConfig(backend->display, backend->va_config);
    }
    vaTerminate(backend->display);
  }
  if (backend->device >= 0) {
    close(backend->device);
  }
  free(backend->coded_copy);
  free(backend->nals);
  free(backend);
}

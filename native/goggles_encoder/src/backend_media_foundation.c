/* Windows: H.264 through Media Foundation, using the synchronous H.264
 * encoder transform that ships with Windows, in its low-latency mode. */
#define COBJMACROS
#include "backend.h"

#include "platform.h"

#include <codecapi.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mftransform.h>
#include <strmif.h>

#include <stdlib.h>
#include <string.h>

enum {
  STREAM_ID = 0,
  TICKS_PER_SECOND = 10000000,  /* Media Foundation time is in 100 ns units */
  KEYFRAME_INTERVAL_SECONDS = 1,
  INITIAL_NAL_CAPACITY = 16
};

/* Codec property ids (from codecapi.h), spelled out here so the build does
 * not depend on which import library a toolchain keeps them in. */
static const GUID PROPERTY_RATE_CONTROL = {  /* CODECAPI_AVEncCommonRateControlMode */
  0x1c0608e9, 0x370c, 0x4710, { 0x8a, 0x58, 0xcb, 0x61, 0x81, 0xc4, 0x24, 0x23 }
};
static const GUID PROPERTY_MEAN_BITRATE = {  /* CODECAPI_AVEncCommonMeanBitRate */
  0xf7222374, 0x2144, 0x4815, { 0xb5, 0x50, 0xa3, 0x7f, 0x8e, 0x12, 0xee, 0x52 }
};
static const GUID PROPERTY_LOW_LATENCY = {  /* CODECAPI_AVLowLatencyMode */
  0x9c27891a, 0xed7a, 0x40e1, { 0x88, 0xe8, 0xb2, 0x27, 0x27, 0xa0, 0x24, 0xee }
};
static const GUID PROPERTY_GOP_SIZE = {  /* CODECAPI_AVEncMPVGOPSize */
  0x95f31b26, 0x95a4, 0x41aa, { 0x93, 0x03, 0x24, 0x6a, 0x7f, 0xc6, 0xee, 0xf1 }
};
static const GUID PROPERTY_B_PICTURES = {  /* CODECAPI_AVEncMPVDefaultBPictureCount */
  0x8d390aac, 0xdc5c, 0x4200, { 0xb5, 0x7f, 0x81, 0x4d, 0x04, 0xba, 0xba, 0xb2 }
};

struct ge_backend {
  ge_backend_config config;
  ge_access_unit_sink sink;
  void* user;
  IMFTransform* transform;
  int com_initialized;
  int media_foundation_started;
  int streaming;
  /* SPS and PPS in Annex B form, as announced by the output type. */
  uint8_t* sequence_header;
  UINT32 sequence_header_size;
  ge_nal* nals;
  size_t nal_capacity;
};

const char* ge_backend_name(void) {
  return "media-foundation";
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

static UINT64 pack_pair(UINT32 high, UINT32 low) {
  return ((UINT64) high << 32) | low;
}

static HRESULT set_common_attributes(IMFMediaType* type, const ge_backend_config* config,
                                     const GUID* subtype) {
  HRESULT result = IMFMediaType_SetGUID(type, &MF_MT_MAJOR_TYPE, &MFMediaType_Video);
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetGUID(type, &MF_MT_SUBTYPE, subtype);
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT64(type, &MF_MT_FRAME_SIZE,
                                    pack_pair(config->width, config->height));
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT64(type, &MF_MT_FRAME_RATE, pack_pair(config->fps, 1));
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT64(type, &MF_MT_PIXEL_ASPECT_RATIO, pack_pair(1, 1));
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT32(type, &MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  }
  return result;
}

static HRESULT set_output_type(ge_backend* backend) {
  IMFMediaType* type = NULL;
  HRESULT result = MFCreateMediaType(&type);
  if (SUCCEEDED(result)) {
    result = set_common_attributes(type, &backend->config, &MFVideoFormat_H264);
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT32(type, &MF_MT_AVG_BITRATE, backend->config.bitrate_bps);
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT32(type, &MF_MT_MPEG2_PROFILE, eAVEncH264VProfile_Main);
  }
  if (SUCCEEDED(result)) {
    result = IMFTransform_SetOutputType(backend->transform, STREAM_ID, type, 0);
  }
  if (type) {
    IMFMediaType_Release(type);
  }
  return result;
}

static HRESULT set_input_type(ge_backend* backend) {
  IMFMediaType* type = NULL;
  HRESULT result = MFCreateMediaType(&type);
  if (SUCCEEDED(result)) {
    result = set_common_attributes(type, &backend->config, &MFVideoFormat_NV12);
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT32(type, &MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
  }
  if (SUCCEEDED(result)) {
    result = IMFMediaType_SetUINT32(type, &MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
  }
  if (SUCCEEDED(result)) {
    result = IMFTransform_SetInputType(backend->transform, STREAM_ID, type, 0);
  }
  if (type) {
    IMFMediaType_Release(type);
  }
  return result;
}

static HRESULT set_codec_number(ICodecAPI* codec, const GUID* property, ULONG value) {
  VARIANT variant;
  VariantInit(&variant);
  variant.vt = VT_UI4;
  variant.ulVal = value;
  return ICodecAPI_SetValue(codec, property, &variant);
}

static HRESULT set_codec_flag(ICodecAPI* codec, const GUID* property, int enabled) {
  VARIANT variant;
  VariantInit(&variant);
  variant.vt = VT_BOOL;
  variant.boolVal = enabled ? VARIANT_TRUE : VARIANT_FALSE;
  return ICodecAPI_SetValue(codec, property, &variant);
}

/* Low-latency mode is required: without it the encoder buffers frames. The
 * other properties tune a stream that already works without them. */
static HRESULT configure_codec(ge_backend* backend) {
  ICodecAPI* codec = NULL;
  HRESULT result = IMFTransform_QueryInterface(backend->transform, &IID_ICodecAPI,
                                               (void**) &codec);
  if (FAILED(result)) {
    return result;
  }
  result = set_codec_flag(codec, &PROPERTY_LOW_LATENCY, 1);
  set_codec_number(codec, &PROPERTY_RATE_CONTROL, eAVEncCommonRateControlMode_CBR);
  set_codec_number(codec, &PROPERTY_MEAN_BITRATE, backend->config.bitrate_bps);
  set_codec_number(codec, &PROPERTY_GOP_SIZE, backend->config.fps * KEYFRAME_INTERVAL_SECONDS);
  set_codec_number(codec, &PROPERTY_B_PICTURES, 0);
  ICodecAPI_Release(codec);
  return result;
}

static HRESULT find_encoder(ge_backend* backend) {
  MFT_REGISTER_TYPE_INFO input = { MFMediaType_Video, MFVideoFormat_NV12 };
  MFT_REGISTER_TYPE_INFO output = { MFMediaType_Video, MFVideoFormat_H264 };
  IMFActivate** candidates = NULL;
  UINT32 count = 0;
  HRESULT result = MFTEnumEx(MFT_CATEGORY_VIDEO_ENCODER,
                             MFT_ENUM_FLAG_SYNCMFT | MFT_ENUM_FLAG_SORTANDFILTER, &input, &output,
                             &candidates, &count);
  if (FAILED(result)) {
    return result;
  }
  result = count > 0 ? IMFActivate_ActivateObject(candidates[0], &IID_IMFTransform,
                                                  (void**) &backend->transform)
                     : MF_E_TOPO_CODEC_NOT_FOUND;
  for (UINT32 index = 0; index < count; index++) {
    IMFActivate_Release(candidates[index]);
  }
  CoTaskMemFree(candidates);
  return result;
}

/* Keeps the SPS and PPS the encoder announces, for encoders that do not
 * repeat them in the stream. Absent is fine: most put them in the stream. */
static void read_sequence_header(ge_backend* backend) {
  IMFMediaType* type = NULL;
  if (FAILED(IMFTransform_GetOutputCurrentType(backend->transform, STREAM_ID, &type))) {
    return;
  }
  UINT8* blob = NULL;
  UINT32 size = 0;
  if (SUCCEEDED(IMFMediaType_GetAllocatedBlob(type, &MF_MT_MPEG_SEQUENCE_HEADER, &blob, &size))) {
    uint8_t* copy = malloc(size);
    if (copy) {
      memcpy(copy, blob, size);
      free(backend->sequence_header);
      backend->sequence_header = copy;
      backend->sequence_header_size = size;
    }
    CoTaskMemFree(blob);
  }
  IMFMediaType_Release(type);
}

static HRESULT start_streaming(ge_backend* backend) {
  HRESULT result = IMFTransform_ProcessMessage(backend->transform,
                                               MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
  if (SUCCEEDED(result)) {
    result = IMFTransform_ProcessMessage(backend->transform, MFT_MESSAGE_NOTIFY_START_OF_STREAM,
                                         0);
  }
  backend->streaming = SUCCEEDED(result);
  return result;
}

static ge_backend* open_failed(ge_backend* backend, const char* step, HRESULT result, char* error,
                               size_t error_size) {
  ge_set_error(error, error_size, "Media Foundation: %s (0x%08lx)", step, (unsigned long) result);
  ge_backend_close(backend);
  return NULL;
}

ge_backend* ge_backend_open(const ge_backend_config* config, ge_access_unit_sink sink, void* user,
                            char* error, size_t error_size) {
  ge_backend* backend = calloc(1, sizeof(*backend));
  if (!backend || !reserve_nals(backend, INITIAL_NAL_CAPACITY)) {
    ge_set_error(error, error_size, "out of memory");
    ge_backend_close(backend);
    return NULL;
  }
  backend->config = *config;
  backend->sink = sink;
  backend->user = user;

  /* When the thread already uses COM in another mode the call fails, and the
   * existing initialisation is used as it is. */
  backend->com_initialized = SUCCEEDED(CoInitializeEx(NULL, COINIT_MULTITHREADED));

  HRESULT result = MFStartup(MF_VERSION, MFSTARTUP_LITE);
  if (FAILED(result)) {
    return open_failed(backend, "cannot start", result, error, error_size);
  }
  backend->media_foundation_started = 1;

  result = find_encoder(backend);
  if (FAILED(result)) {
    return open_failed(backend, "no H.264 encoder is installed", result, error, error_size);
  }
  result = set_output_type(backend);
  if (FAILED(result)) {
    return open_failed(backend, "the encoder rejected the stream format", result, error,
                       error_size);
  }
  result = set_input_type(backend);
  if (FAILED(result)) {
    return open_failed(backend, "the encoder rejected the frame format", result, error,
                       error_size);
  }
  result = configure_codec(backend);
  if (FAILED(result)) {
    return open_failed(backend, "the encoder has no low-latency mode", result, error, error_size);
  }
  result = start_streaming(backend);
  if (FAILED(result)) {
    return open_failed(backend, "the encoder did not start", result, error, error_size);
  }
  read_sequence_header(backend);
  return backend;
}

static int has_type(const ge_nal* nals, size_t count, int type) {
  for (size_t index = 0; index < count; index++) {
    if (nals[index].size > 0 && (nals[index].data[0] & GE_NAL_TYPE_MASK) == type) {
      return 1;
    }
  }
  return 0;
}

/* Sends one encoded picture to the sink, with the announced SPS and PPS in
 * front when it is a keyframe that does not carry its own. */
static void deliver(ge_backend* backend, const uint8_t* data, size_t size, double seconds) {
  size_t units = ge_split_annex_b(data, size, NULL, 0);
  size_t header_units = ge_split_annex_b(backend->sequence_header, backend->sequence_header_size,
                                         NULL, 0);
  if (units == 0 || !reserve_nals(backend, header_units + units)) {
    return;
  }
  ge_nal* picture = backend->nals + header_units;
  ge_split_annex_b(data, size, picture, units);

  if (header_units > 0 && ge_contains_idr(picture, units) &&
      !has_type(picture, units, GE_NAL_SPS)) {
    ge_split_annex_b(backend->sequence_header, backend->sequence_header_size, backend->nals,
                     header_units);
    backend->sink(backend->user, backend->nals, header_units + units, seconds);
  } else {
    backend->sink(backend->user, picture, units, seconds);
  }
}

static void deliver_sample(ge_backend* backend, IMFSample* sample) {
  IMFMediaBuffer* buffer = NULL;
  LONGLONG time = 0;
  BYTE* data = NULL;
  DWORD size = 0;

  IMFSample_GetSampleTime(sample, &time);
  if (FAILED(IMFSample_ConvertToContiguousBuffer(sample, &buffer))) {
    return;
  }
  if (SUCCEEDED(IMFMediaBuffer_Lock(buffer, &data, NULL, &size))) {
    deliver(backend, data, size, (double) time / TICKS_PER_SECOND);
    IMFMediaBuffer_Unlock(buffer);
  }
  IMFMediaBuffer_Release(buffer);
}

static HRESULT create_sample(DWORD capacity, IMFSample** sample, IMFMediaBuffer** buffer) {
  *sample = NULL;
  *buffer = NULL;
  HRESULT result = MFCreateMemoryBuffer(capacity, buffer);
  if (SUCCEEDED(result)) {
    result = MFCreateSample(sample);
  }
  if (SUCCEEDED(result)) {
    result = IMFSample_AddBuffer(*sample, *buffer);
  }
  if (FAILED(result)) {
    if (*sample) {
      IMFSample_Release(*sample);
      *sample = NULL;
    }
    if (*buffer) {
      IMFMediaBuffer_Release(*buffer);
      *buffer = NULL;
    }
  }
  return result;
}

/* After a format change the encoder offers its new output type; accept it. */
static HRESULT accept_new_output_type(ge_backend* backend) {
  IMFMediaType* type = NULL;
  HRESULT result = IMFTransform_GetOutputAvailableType(backend->transform, STREAM_ID, 0, &type);
  if (SUCCEEDED(result)) {
    result = IMFTransform_SetOutputType(backend->transform, STREAM_ID, type, 0);
    IMFMediaType_Release(type);
  }
  if (SUCCEEDED(result)) {
    read_sequence_header(backend);
  }
  return result;
}

/* Takes one finished picture from the encoder, if it has one. Returns S_OK
 * after delivering a picture, MF_E_TRANSFORM_NEED_MORE_INPUT when the encoder
 * has nothing more, or the failure. */
static HRESULT take_output(ge_backend* backend) {
  MFT_OUTPUT_STREAM_INFO info = { 0 };
  MFT_OUTPUT_DATA_BUFFER output = { 0 };
  IMFMediaBuffer* buffer = NULL;
  DWORD status = 0;

  HRESULT result = IMFTransform_GetOutputStreamInfo(backend->transform, STREAM_ID, &info);
  if (FAILED(result)) {
    return result;
  }
  if (!(info.dwFlags & MFT_OUTPUT_STREAM_PROVIDES_SAMPLES)) {
    DWORD uncompressed = backend->config.width * backend->config.height * 3 / 2;
    result = create_sample(info.cbSize > 0 ? info.cbSize : uncompressed, &output.pSample, &buffer);
    if (FAILED(result)) {
      return result;
    }
  }

  output.dwStreamID = STREAM_ID;
  result = IMFTransform_ProcessOutput(backend->transform, 0, 1, &output, &status);
  if (output.pEvents) {
    IMFCollection_Release(output.pEvents);
  }
  if (result == MF_E_TRANSFORM_STREAM_CHANGE) {
    result = accept_new_output_type(backend);
  } else if (SUCCEEDED(result) && output.pSample) {
    deliver_sample(backend, output.pSample);
  }
  if (output.pSample) {
    IMFSample_Release(output.pSample);
  }
  if (buffer) {
    IMFMediaBuffer_Release(buffer);
  }
  return result;
}

static HRESULT drain_output(ge_backend* backend) {
  HRESULT result = S_OK;
  while (SUCCEEDED(result)) {
    result = take_output(backend);
  }
  return result == MF_E_TRANSFORM_NEED_MORE_INPUT ? S_OK : result;
}

static HRESULT submit_frame(ge_backend* backend, const ge_nv12_frame* frame, double seconds) {
  DWORD luma_size = backend->config.width * backend->config.height;
  DWORD chroma_size = luma_size / 2;
  IMFSample* sample = NULL;
  IMFMediaBuffer* buffer = NULL;
  BYTE* target = NULL;

  HRESULT result = create_sample(luma_size + chroma_size, &sample, &buffer);
  if (FAILED(result)) {
    return result;
  }
  result = IMFMediaBuffer_Lock(buffer, &target, NULL, NULL);
  if (SUCCEEDED(result)) {
    memcpy(target, frame->y, luma_size);
    memcpy(target + luma_size, frame->cbcr, chroma_size);
    IMFMediaBuffer_Unlock(buffer);
    result = IMFMediaBuffer_SetCurrentLength(buffer, luma_size + chroma_size);
  }
  if (SUCCEEDED(result)) {
    result = IMFSample_SetSampleTime(sample, (LONGLONG) (seconds * TICKS_PER_SECOND));
  }
  if (SUCCEEDED(result)) {
    result = IMFSample_SetSampleDuration(sample, TICKS_PER_SECOND / backend->config.fps);
  }
  if (SUCCEEDED(result)) {
    result = IMFTransform_ProcessInput(backend->transform, STREAM_ID, sample, 0);
  }
  IMFSample_Release(sample);
  IMFMediaBuffer_Release(buffer);
  return result;
}

int ge_backend_encode(ge_backend* backend, const ge_nv12_frame* frame, double timestamp_seconds,
                      char* error, size_t error_size) {
  HRESULT result = submit_frame(backend, frame, timestamp_seconds);
  if (SUCCEEDED(result)) {
    result = drain_output(backend);
  }
  if (FAILED(result)) {
    ge_set_error(error, error_size, "Media Foundation failed to encode a frame (0x%08lx)",
                 (unsigned long) result);
    return 0;
  }
  return 1;
}

void ge_backend_close(ge_backend* backend) {
  if (!backend) {
    return;
  }
  if (backend->transform) {
    if (backend->streaming) {
      IMFTransform_ProcessMessage(backend->transform, MFT_MESSAGE_NOTIFY_END_OF_STREAM, 0);
      IMFTransform_ProcessMessage(backend->transform, MFT_MESSAGE_NOTIFY_END_STREAMING, 0);
    }
    IMFTransform_Release(backend->transform);
  }
  if (backend->media_foundation_started) {
    MFShutdown();
  }
  if (backend->com_initialized) {
    CoUninitialize();
  }
  free(backend->sequence_header);
  free(backend->nals);
  free(backend);
}

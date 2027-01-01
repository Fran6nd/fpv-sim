/* macOS: hardware H.264 through VideoToolbox (VTCompressionSession). */
#include "backend.h"

#include "platform.h"

#include <CoreFoundation/CoreFoundation.h>
#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <VideoToolbox/VideoToolbox.h>

#include <stdlib.h>
#include <string.h>

enum {
  TIMESCALE = 90000,
  KEYFRAME_INTERVAL_SECONDS = 1,
  AVCC_LENGTH_SIZE = 4,
  LUMA_PLANE = 0,
  CHROMA_PLANE = 1,
  INITIAL_NAL_CAPACITY = 16
};

struct ge_backend {
  VTCompressionSessionRef session;
  ge_backend_config config;
  ge_access_unit_sink sink;
  void* user;
  /* Scratch list of NAL units, used only on the encoder's output thread. */
  ge_nal* nals;
  size_t nal_capacity;
};

const char* ge_backend_name(void) {
  return "videotoolbox";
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

static int is_keyframe(CMSampleBufferRef sample) {
  CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, false);
  if (!attachments || CFArrayGetCount(attachments) == 0) {
    return 1;
  }
  CFDictionaryRef first = CFArrayGetValueAtIndex(attachments, 0);
  return !CFDictionaryContainsKey(first, kCMSampleAttachmentKey_NotSync);
}

/* Puts the SPS and PPS of the sample's format at the front of the NAL list.
 * Returns how many were stored, or -1 on failure. */
static long parameter_sets(ge_backend* backend, CMSampleBufferRef sample) {
  CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
  size_t count = 0;
  if (!format || CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                   format, 0, NULL, NULL, &count, NULL) != noErr) {
    return -1;
  }
  if (!reserve_nals(backend, count)) {
    return -1;
  }
  for (size_t index = 0; index < count; index++) {
    const uint8_t* data = NULL;
    size_t size = 0;
    if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
          format, index, &data, &size, NULL, NULL) != noErr) {
      return -1;
    }
    backend->nals[index].data = data;
    backend->nals[index].size = size;
  }
  return (long) count;
}

static void deliver(ge_backend* backend, CMSampleBufferRef sample, const uint8_t* data,
                    size_t size) {
  size_t leading = 0;
  if (is_keyframe(sample)) {
    long sets = parameter_sets(backend, sample);
    if (sets < 0) {
      return;
    }
    leading = (size_t) sets;
  }

  size_t slices = ge_split_length_prefixed(data, size, AVCC_LENGTH_SIZE, NULL, 0);
  if (!reserve_nals(backend, leading + slices)) {
    return;
  }
  ge_split_length_prefixed(data, size, AVCC_LENGTH_SIZE, backend->nals + leading, slices);

  CMTime time = CMSampleBufferGetPresentationTimeStamp(sample);
  backend->sink(backend->user, backend->nals, leading + slices, CMTimeGetSeconds(time));
}

static void on_encoded(void* context, void* frame_context, OSStatus status, VTEncodeInfoFlags flags,
                       CMSampleBufferRef sample) {
  ge_backend* backend = context;
  (void) frame_context;

  if (status != noErr || !sample || (flags & kVTEncodeInfo_FrameDropped) ||
      !CMSampleBufferDataIsReady(sample)) {
    return;
  }
  CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
  if (!block) {
    return;
  }

  CMBlockBufferRef contiguous = NULL;
  if (CMBlockBufferCreateContiguous(kCFAllocatorDefault, block, kCFAllocatorDefault, NULL, 0, 0, 0,
                                    &contiguous) != kCMBlockBufferNoErr) {
    return;
  }
  char* data = NULL;
  size_t size = 0;
  if (CMBlockBufferGetDataPointer(contiguous, 0, NULL, &size, &data) == kCMBlockBufferNoErr) {
    deliver(backend, sample, (const uint8_t*) data, size);
  }
  CFRelease(contiguous);
}

static CFNumberRef number(int32_t value) {
  return CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &value);
}

static OSStatus set_number(VTCompressionSessionRef session, CFStringRef key, int32_t value) {
  CFNumberRef boxed = number(value);
  OSStatus status = VTSessionSetProperty(session, key, boxed);
  CFRelease(boxed);
  return status;
}

static CFDictionaryRef source_attributes(const ge_backend_config* config) {
  CFNumberRef format = number((int32_t) kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
  CFNumberRef width = number((int32_t) config->width);
  CFNumberRef height = number((int32_t) config->height);
  const void* keys[] = {
    kCVPixelBufferPixelFormatTypeKey, kCVPixelBufferWidthKey, kCVPixelBufferHeightKey,
  };
  const void* values[] = { format, width, height };
  CFDictionaryRef attributes = CFDictionaryCreate(
    kCFAllocatorDefault, keys, values, 3, &kCFTypeDictionaryKeyCallBacks,
    &kCFTypeDictionaryValueCallBacks);
  CFRelease(format);
  CFRelease(width);
  CFRelease(height);
  return attributes;
}

/* Low-latency rate control makes the encoder emit every frame at once and
 * hold the bitrate tightly. Returns NULL on a system older than the mode
 * (macOS 11.3); the engine itself runs on macOS 11.0. */
static CFDictionaryRef low_latency_specification(void) {
  if (__builtin_available(macOS 11.3, *)) {
    const void* keys[] = { kVTVideoEncoderSpecification_EnableLowLatencyRateControl };
    const void* values[] = { kCFBooleanTrue };
    return CFDictionaryCreate(kCFAllocatorDefault, keys, values, 1,
                              &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
  }
  return NULL;
}

static OSStatus create_session(ge_backend* backend, CFDictionaryRef specification) {
  CFDictionaryRef attributes = source_attributes(&backend->config);
  OSStatus status = VTCompressionSessionCreate(
    kCFAllocatorDefault, (int32_t) backend->config.width, (int32_t) backend->config.height,
    kCMVideoCodecType_H264, specification, attributes, NULL, on_encoded, backend,
    &backend->session);
  CFRelease(attributes);
  return status;
}

/* Settings the stream depends on; a failure here is an error. */
static OSStatus configure_required(ge_backend* backend) {
  VTCompressionSessionRef session = backend->session;
  int32_t fps = (int32_t) backend->config.fps;
  OSStatus status = VTSessionSetProperty(session, kVTCompressionPropertyKey_RealTime,
                                         kCFBooleanTrue);
  if (status == noErr) {
    status = VTSessionSetProperty(session, kVTCompressionPropertyKey_AllowFrameReordering,
                                  kCFBooleanFalse);
  }
  if (status == noErr) {
    status = set_number(session, kVTCompressionPropertyKey_AverageBitRate,
                        (int32_t) backend->config.bitrate_bps);
  }
  if (status == noErr) {
    status = set_number(session, kVTCompressionPropertyKey_MaxKeyFrameInterval,
                        fps * KEYFRAME_INTERVAL_SECONDS);
  }
  return status;
}

/* Hints and labels; encoders that do not know one of them still work. */
static void configure_optional(ge_backend* backend) {
  VTCompressionSessionRef session = backend->session;
  VTSessionSetProperty(session, kVTCompressionPropertyKey_ProfileLevel,
                       kVTProfileLevel_H264_Main_AutoLevel);
  set_number(session, kVTCompressionPropertyKey_ExpectedFrameRate, (int32_t) backend->config.fps);
  set_number(session, kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration,
             KEYFRAME_INTERVAL_SECONDS);
  VTSessionSetProperty(session, kVTCompressionPropertyKey_ColorPrimaries,
                       kCVImageBufferColorPrimaries_ITU_R_709_2);
  VTSessionSetProperty(session, kVTCompressionPropertyKey_TransferFunction,
                       kCVImageBufferTransferFunction_ITU_R_709_2);
  VTSessionSetProperty(session, kVTCompressionPropertyKey_YCbCrMatrix,
                       kCVImageBufferYCbCrMatrix_ITU_R_709_2);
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

  CFDictionaryRef specification = low_latency_specification();
  OSStatus status = create_session(backend, specification);
  if (specification) {
    CFRelease(specification);
    if (status != noErr) {
      /* Encoders without the low-latency mode still work in real-time mode. */
      status = create_session(backend, NULL);
    }
  }
  if (status != noErr) {
    ge_set_error(error, error_size, "VideoToolbox could not create an H.264 encoder (%d)",
                 (int) status);
    ge_backend_close(backend);
    return NULL;
  }

  status = configure_required(backend);
  if (status == noErr) {
    configure_optional(backend);
    status = VTCompressionSessionPrepareToEncodeFrames(backend->session);
  }
  if (status != noErr) {
    ge_set_error(error, error_size, "VideoToolbox rejected the encoder settings (%d)",
                 (int) status);
    ge_backend_close(backend);
    return NULL;
  }
  return backend;
}

static void copy_plane(CVPixelBufferRef buffer, size_t plane, const uint8_t* source, size_t width,
                       size_t rows) {
  uint8_t* target = CVPixelBufferGetBaseAddressOfPlane(buffer, plane);
  size_t target_stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane);
  for (size_t row = 0; row < rows; row++) {
    memcpy(target + row * target_stride, source + row * width, width);
  }
}

int ge_backend_encode(ge_backend* backend, const ge_nv12_frame* frame, double timestamp_seconds,
                      char* error, size_t error_size) {
  CVPixelBufferPoolRef pool = VTCompressionSessionGetPixelBufferPool(backend->session);
  CVPixelBufferRef buffer = NULL;
  if (!pool || CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) !=
                 kCVReturnSuccess) {
    ge_set_error(error, error_size, "VideoToolbox has no frame buffer available");
    return 0;
  }
  if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess) {
    ge_set_error(error, error_size, "cannot write to the VideoToolbox frame buffer");
    CVPixelBufferRelease(buffer);
    return 0;
  }
  copy_plane(buffer, LUMA_PLANE, frame->y, backend->config.width, backend->config.height);
  copy_plane(buffer, CHROMA_PLANE, frame->cbcr, backend->config.width, backend->config.height / 2);
  CVPixelBufferUnlockBaseAddress(buffer, 0);

  CMTime time = CMTimeMakeWithSeconds(timestamp_seconds, TIMESCALE);
  OSStatus status = VTCompressionSessionEncodeFrame(backend->session, buffer, time, kCMTimeInvalid,
                                                    NULL, NULL, NULL);
  CVPixelBufferRelease(buffer);
  if (status != noErr) {
    ge_set_error(error, error_size, "VideoToolbox failed to encode a frame (%d)", (int) status);
    return 0;
  }
  return 1;
}

void ge_backend_close(ge_backend* backend) {
  if (!backend) {
    return;
  }
  if (backend->session) {
    VTCompressionSessionCompleteFrames(backend->session, kCMTimeInvalid);
    VTCompressionSessionInvalidate(backend->session);
    CFRelease(backend->session);
  }
  free(backend->nals);
  free(backend);
}

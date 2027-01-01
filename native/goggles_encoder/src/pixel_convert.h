/* RGBA to NV12 conversion (BT.709, video range) for the encoder's input. */
#ifndef GE_PIXEL_CONVERT_H
#define GE_PIXEL_CONVERT_H

#include <stddef.h>
#include <stdint.h>

/* Video-range BT.709 luma and chroma of one gamma-encoded RGB triple. */
uint8_t ge_luma(uint32_t r, uint32_t g, uint32_t b);
uint8_t ge_chroma_blue(uint32_t r, uint32_t g, uint32_t b);
uint8_t ge_chroma_red(uint32_t r, uint32_t g, uint32_t b);

/* Bytes needed for an NV12 image: a full-size Y plane, then interleaved CbCr
 * at half resolution. Width and height must be even. */
size_t ge_nv12_size(uint32_t width, uint32_t height);

/* Converts `height` rows of `width` RGBA pixels, `rgba_stride` bytes apart,
 * into tightly packed NV12: `y` gets width*height bytes, `cbcr` gets
 * width*height/2. Chroma is the average of each 2x2 block. */
void ge_rgba_to_nv12(const uint8_t* rgba, size_t rgba_stride, uint32_t width, uint32_t height,
                     uint8_t* y, uint8_t* cbcr);

#endif

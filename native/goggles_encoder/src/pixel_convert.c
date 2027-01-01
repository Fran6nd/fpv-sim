#include "pixel_convert.h"

/* BT.709 video-range coefficients scaled by 256. Luma weights sum to 220 so
 * white lands on 235; each chroma row sums to zero so grey stays at 128. */
enum {
  FIXED_SHIFT = 8,
  FIXED_HALF = 1 << (FIXED_SHIFT - 1),
  LUMA_R = 47, LUMA_G = 157, LUMA_B = 16, LUMA_OFFSET = 16,
  CB_R = -26, CB_G = -86, CB_B = 112,
  CR_R = 112, CR_G = -102, CR_B = -10,
  CHROMA_OFFSET = 128,
  BYTES_PER_PIXEL = 4
};

static uint8_t clamp_byte(int32_t value) {
  if (value < 0) {
    return 0;
  }
  return (uint8_t) (value > 255 ? 255 : value);
}

static int32_t scaled(int32_t sum) {
  /* Floor division by 256 with rounding; an arithmetic shift is not portable
   * for negative values. */
  int32_t biased = sum + FIXED_HALF;
  return biased >= 0 ? biased >> FIXED_SHIFT : -((-biased + (1 << FIXED_SHIFT) - 1) >> FIXED_SHIFT);
}

uint8_t ge_luma(uint32_t r, uint32_t g, uint32_t b) {
  int32_t sum = LUMA_R * (int32_t) r + LUMA_G * (int32_t) g + LUMA_B * (int32_t) b;
  return clamp_byte(LUMA_OFFSET + scaled(sum));
}

uint8_t ge_chroma_blue(uint32_t r, uint32_t g, uint32_t b) {
  int32_t sum = CB_R * (int32_t) r + CB_G * (int32_t) g + CB_B * (int32_t) b;
  return clamp_byte(CHROMA_OFFSET + scaled(sum));
}

uint8_t ge_chroma_red(uint32_t r, uint32_t g, uint32_t b) {
  int32_t sum = CR_R * (int32_t) r + CR_G * (int32_t) g + CR_B * (int32_t) b;
  return clamp_byte(CHROMA_OFFSET + scaled(sum));
}

size_t ge_nv12_size(uint32_t width, uint32_t height) {
  return (size_t) width * height * 3 / 2;
}

void ge_rgba_to_nv12(const uint8_t* rgba, size_t rgba_stride, uint32_t width, uint32_t height,
                     uint8_t* y, uint8_t* cbcr) {
  for (uint32_t row = 0; row < height; row += 2) {
    const uint8_t* top = rgba + (size_t) row * rgba_stride;
    const uint8_t* bottom = top + rgba_stride;
    uint8_t* y_top = y + (size_t) row * width;
    uint8_t* y_bottom = y_top + width;
    uint8_t* chroma = cbcr + (size_t) (row / 2) * width;

    for (uint32_t column = 0; column < width; column += 2) {
      const uint8_t* a = top + (size_t) column * BYTES_PER_PIXEL;
      const uint8_t* b = a + BYTES_PER_PIXEL;
      const uint8_t* c = bottom + (size_t) column * BYTES_PER_PIXEL;
      const uint8_t* d = c + BYTES_PER_PIXEL;

      y_top[column] = ge_luma(a[0], a[1], a[2]);
      y_top[column + 1] = ge_luma(b[0], b[1], b[2]);
      y_bottom[column] = ge_luma(c[0], c[1], c[2]);
      y_bottom[column + 1] = ge_luma(d[0], d[1], d[2]);

      uint32_t red = (a[0] + b[0] + c[0] + d[0] + 2u) >> 2;
      uint32_t green = (a[1] + b[1] + c[1] + d[1] + 2u) >> 2;
      uint32_t blue = (a[2] + b[2] + c[2] + d[2] + 2u) >> 2;
      chroma[column] = ge_chroma_blue(red, green, blue);
      chroma[column + 1] = ge_chroma_red(red, green, blue);
    }
  }
}

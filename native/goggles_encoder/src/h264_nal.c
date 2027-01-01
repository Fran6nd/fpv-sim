#include "h264_nal.h"

/* Length of the start code at `position`, or 0 when there is none. */
static size_t start_code_at(const uint8_t* stream, size_t size, size_t position) {
  if (position + 3 <= size && stream[position] == 0 && stream[position + 1] == 0) {
    if (stream[position + 2] == 1) {
      return 3;
    }
    if (position + 4 <= size && stream[position + 2] == 0 && stream[position + 3] == 1) {
      return 4;
    }
  }
  return 0;
}

static void store(ge_nal* nals, size_t capacity, size_t index, const uint8_t* data, size_t size) {
  if (index < capacity) {
    nals[index].data = data;
    nals[index].size = size;
  }
}

size_t ge_split_annex_b(const uint8_t* stream, size_t size, ge_nal* nals, size_t capacity) {
  size_t count = 0;
  size_t position = 0;
  size_t unit_start = 0;
  int in_unit = 0;

  while (position < size) {
    size_t code = start_code_at(stream, size, position);
    if (code == 0) {
      position++;
      continue;
    }
    if (in_unit && position > unit_start) {
      store(nals, capacity, count++, stream + unit_start, position - unit_start);
    }
    position += code;
    unit_start = position;
    in_unit = 1;
  }
  if (in_unit && size > unit_start) {
    store(nals, capacity, count++, stream + unit_start, size - unit_start);
  }
  return count;
}

size_t ge_split_length_prefixed(const uint8_t* stream, size_t size, size_t length_size,
                                ge_nal* nals, size_t capacity) {
  size_t count = 0;
  size_t position = 0;

  if (length_size < 1 || length_size > 4) {
    return 0;
  }
  while (position + length_size <= size) {
    size_t unit_size = 0;
    for (size_t index = 0; index < length_size; index++) {
      unit_size = (unit_size << 8) | stream[position + index];
    }
    position += length_size;
    if (unit_size > size - position) {
      break;
    }
    if (unit_size > 0) {
      store(nals, capacity, count++, stream + position, unit_size);
    }
    position += unit_size;
  }
  return count;
}

int ge_contains_idr(const ge_nal* nals, size_t count) {
  for (size_t index = 0; index < count; index++) {
    if (nals[index].size > 0 && (nals[index].data[0] & GE_NAL_TYPE_MASK) == GE_NAL_SLICE_IDR) {
      return 1;
    }
  }
  return 0;
}

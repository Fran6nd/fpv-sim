-- Parser for Ace of Spades maps (.vxl): 512 x 512 columns, 64 voxels deep,
-- Z pointing DOWN (z = 0 is the sky, z = 63 the lowest level).
--
-- The file has no header. Columns follow one another, y outermost, and each
-- is a run of spans:
--
--   uint8  N   length of the span in 4-byte words, 0 for the column's last
--   uint8  S   z of the span's first coloured voxel
--   uint8  E   z of its last coloured voxel (S - 1 when it has none)
--   uint8  A   z where the air above the span starts
--   colour x (E - S + 1)       the voxels S..E: the top of a solid run
--   colour x (N - 1 - those)   the bottom of that run, which ends just above
--                              the next span's A
--
-- A colour is 4 bytes: blue, green, red and a shading byte. Everything between
-- A and S is air; everything else that has no colour is solid and out of
-- sight. Below the last span the column is solid down to the bottom.
--
-- vxl.parse returns a voxel grid (src/util/voxel_grid.lua) of 512 x 512 x 64
-- whose coloured voxels are exactly the ones the file stores a colour for.

local bit = require 'bit'
local voxel_grid = require 'src.util.voxel_grid'

local band, bnot, lshift = bit.band, bit.bnot, bit.lshift
local byte = string.byte

local vxl = {}

vxl.SIZE = 512
vxl.DEPTH = 64
-- Colour to show a solid voxel in when the file keeps none for it (the sides
-- of the map's outer edge, for one).
vxl.INTERIOR_COLOR = 0x674028

local SIZE, DEPTH = vxl.SIZE, vxl.DEPTH
local SPAN_HEADER = 4
local COLOR_BYTES = 4
-- Smallest possible map: every column a single span with no colour.
local MIN_BYTES = SIZE * SIZE * SPAN_HEADER

local function fail(message, ...)
  error('vxl: ' .. message:format(...), 0)
end

-- Bits first..last of a 32-bit word (0 <= first <= last <= 31).
local function range_mask(first, last)
  local count = last - first + 1
  if count == 32 then
    return -1
  end
  return lshift(lshift(1, count) - 1, first)
end

-- Clears the bits z = first..last of a column that starts at `word`.
local function clear_range(bits, word, first, last)
  if first > last then
    return
  end
  if first < 32 then
    local stop = last < 32 and last or 31
    bits[word] = band(bits[word], bnot(range_mask(first, stop)))
  end
  if last >= 32 then
    local start = first > 32 and first or 32
    bits[word + 1] = band(bits[word + 1], bnot(range_mask(start - 32, last - 32)))
  end
end

-- data: the file's bytes as a string.
function vxl.parse(data)
  if type(data) ~= 'string' then
    error(('vxl: parse expects the file bytes as a string, got %s'):format(type(data)), 2)
  end
  local length = #data
  if length < MIN_BYTES then
    fail('truncated: %d bytes cannot hold %d x %d columns (at least %d bytes)', length, SIZE, SIZE, MIN_BYTES)
  end

  -- Every coloured voxel takes 4 bytes of the file, which bounds their number.
  local g = voxel_grid.new(SIZE, SIZE, DEPTH, math.floor(length / COLOR_BYTES))
  local bits, color_first, color_z, color_rgb = g.bits, g.color_first, g.color_z, g.color_rgb
  local at = 0
  local colors = 0

  for y = 0, SIZE - 1 do
    for x = 0, SIZE - 1 do
      local column = y * SIZE + x
      local word = column * 2
      bits[word], bits[word + 1] = -1, -1
      color_first[column] = colors
      -- z below which the column is already decided.
      local decided = 0
      local first_span = true
      while true do
        if at + SPAN_HEADER > length then
          fail('truncated: the data ends inside column %d %d', x, y)
        end
        local words, start, finish, air = byte(data, at + 1, at + 4)
        if first_span then
          air = 0
          first_span = false
        end
        local top = finish - start + 1
        if start > DEPTH or finish >= DEPTH or top < 0 then
          fail('bad span in column %d %d: coloured voxels %d..%d do not fit a depth of %d', x, y, start, finish, DEPTH)
        end
        if air < decided or start < air then
          fail('bad span in column %d %d: air from %d, colours from %d, after a span reaching %d',
            x, y, air, start, decided)
        end
        if at + SPAN_HEADER + top * COLOR_BYTES > length then
          fail('truncated: the data ends inside column %d %d', x, y)
        end
        clear_range(bits, word, air, start - 1)

        local color_at = at + SPAN_HEADER
        for offset = 0, top - 1 do
          local blue, green, red = byte(data, color_at + 1, color_at + 3)
          color_z[colors] = start + offset
          color_rgb[colors] = red * 65536 + green * 256 + blue
          colors = colors + 1
          color_at = color_at + COLOR_BYTES
        end
        decided = finish + 1

        if words == 0 then
          at = color_at
          break
        end

        local bottom = words - 1 - top
        if bottom < 0 then
          fail('bad span in column %d %d: a length of %d words cannot hold its %d coloured voxels', x, y, words, top)
        end
        at = at + words * 4
        if at + SPAN_HEADER > length then
          fail('truncated: the data ends inside column %d %d', x, y)
        end
        local next_air = byte(data, at + 4)
        local bottom_start = next_air - bottom
        if next_air > DEPTH or bottom_start < decided then
          fail('bad span in column %d %d: %d bottom voxels ending at %d overlap the span above (which reaches %d)',
            x, y, bottom, next_air, decided)
        end
        for offset = 0, bottom - 1 do
          local blue, green, red = byte(data, color_at + 1, color_at + 3)
          color_z[colors] = bottom_start + offset
          color_rgb[colors] = red * 65536 + green * 256 + blue
          colors = colors + 1
          color_at = color_at + COLOR_BYTES
        end
        decided = next_air
      end
    end
  end
  color_first[SIZE * SIZE] = colors
  g.color_count = colors

  if at ~= length then
    fail('%d unexpected bytes after the last column', length - at)
  end
  return g
end

return vxl

-- Parser for KV6 voxel models (the model format of Ace of Spades).
--
-- File layout, all little-endian:
--
--   char[4]  "Kvxl"
--   uint32   size x, size y, size z
--   float    pivot x, pivot y, pivot z      in voxels, from the model's corner
--   uint32   voxel count
--   voxel  x count:   uint8 blue, green, red, uint8 unused,
--                     uint16 z, uint8 visible faces, uint8 lighting
--   uint32 x size x:           voxels in each x slab
--   uint16 x size x * size y:  voxels in each column, x outermost
--
-- Voxels are stored column by column, x then y, with z rising inside a column.
-- The file holds only voxels with a face in the open; air sealed inside a
-- closed shell is therefore solid, and is filled in on reading.
--
-- kv6.parse returns a voxel grid (src/util/voxel_grid.lua) with in addition:
--   pivot_x, pivot_y, pivot_z   the point the model is built about, in voxels
--   voxel_count                 solid voxels, sealed interior included
-- grid.color_count is the number of voxels the file stores, all coloured.
-- The visible-face and lighting bytes are not kept: which faces show follows
-- from solidity, and lighting is the renderer's business.

local bit = require 'bit'
local bytes = require 'src.util.bytes'
local voxel_grid = require 'src.util.voxel_grid'

local band, rshift = bit.band, bit.rshift
local byte = string.byte

local kv6 = {}

local MAGIC = 'Kvxl'
local HEADER_BYTES = 32
local VOXEL_BYTES = 8
-- Largest extent along one axis the format's own tools accept.
local MAX_EXTENT = 4096

local function fail(message, ...)
  error('kv6: ' .. message:format(...), 0)
end

local function finite(x)
  return x == x and x ~= math.huge and x ~= -math.huge
end

local function read_header(data)
  if #data < HEADER_BYTES then
    fail('truncated header (%d bytes, a header is %d)', #data, HEADER_BYTES)
  end
  if data:sub(1, 4) ~= MAGIC then
    fail("not a KV6 model (it does not start with '%s')", MAGIC)
  end
  local reader = bytes.reader(data)
  reader:bytes(4)
  local header = {
    size_x = reader:u32(), size_y = reader:u32(), size_z = reader:u32(),
    pivot_x = reader:f32(), pivot_y = reader:f32(), pivot_z = reader:f32(),
    count = reader:u32(),
  }
  local sx, sy, sz = header.size_x, header.size_y, header.size_z
  if sx < 1 or sy < 1 or sz < 1 or sx > MAX_EXTENT or sy > MAX_EXTENT or sz > MAX_EXTENT then
    fail('invalid size %d x %d x %d (each side must be 1 to %d)', sx, sy, sz, MAX_EXTENT)
  end
  if sx * sy * sz > voxel_grid.MAX_CELLS then
    fail('%d x %d x %d is more than the %d voxels supported', sx, sy, sz, voxel_grid.MAX_CELLS)
  end
  if not (finite(header.pivot_x) and finite(header.pivot_y) and finite(header.pivot_z)) then
    fail('the pivot is not a finite point')
  end
  return header
end

-- data: the file's bytes as a string.
function kv6.parse(data)
  if type(data) ~= 'string' then
    error(('kv6: parse expects the file bytes as a string, got %s'):format(type(data)), 2)
  end
  local header = read_header(data)
  local sx, sy, sz, count = header.size_x, header.size_y, header.size_z, header.count

  local voxels_at = HEADER_BYTES
  local slabs_at = voxels_at + count * VOXEL_BYTES
  local columns_at = slabs_at + sx * 4
  local expected = columns_at + sx * sy * 2
  if #data < expected then
    fail('truncated: %d voxels in %d x %d columns need %d bytes, the file has %d',
      count, sx, sy, expected, #data)
  end
  if #data > expected then
    fail('%d unexpected bytes after the column table', #data - expected)
  end

  local g = voxel_grid.new(sx, sy, sz, count)
  local words = g.words
  local bits, color_first, color_z, color_rgb = g.bits, g.color_first, g.color_z, g.color_rgb

  -- The file walks columns x-outermost, the grid indexes them y-outermost, so
  -- the start of every column's colours is laid out before any are written.
  local total = 0
  for y = 0, sy - 1 do
    for x = 0, sx - 1 do
      local at = columns_at + (x * sy + y) * 2
      local low, high = byte(data, at + 1, at + 2)
      color_first[y * sx + x] = total
      total = total + low + high * 256
    end
  end
  color_first[sx * sy] = total
  if total ~= count then
    fail('corrupted: the columns hold %d voxels, the header says %d', total, count)
  end

  local position = voxels_at
  for x = 0, sx - 1 do
    local slab_at = slabs_at + x * 4
    local s0, s1, s2, s3 = byte(data, slab_at + 1, slab_at + 4)
    local slab_expected = s0 + s1 * 256 + s2 * 65536 + s3 * 16777216
    local slab_count = 0
    for y = 0, sy - 1 do
      local column = y * sx + x
      local last = -1
      for index = color_first[column], color_first[column + 1] - 1 do
        local blue, green, red, _, z_low, z_high = byte(data, position + 1, position + 6)
        local z = z_low + z_high * 256
        if z >= sz then
          fail('corrupted: a voxel of column %d %d is at z %d, below the model (depth %d)', x, y, z, sz)
        end
        if z <= last then
          fail('corrupted: column %d %d is not sorted by z', x, y)
        end
        last = z
        color_z[index] = z
        color_rgb[index] = red * 65536 + green * 256 + blue
        local word = column * words + rshift(z, 5)
        bits[word] = bit.bor(bits[word], bit.lshift(1, band(z, 31)))
        position = position + VOXEL_BYTES
        slab_count = slab_count + 1
      end
    end
    if slab_count ~= slab_expected then
      fail('corrupted: x slab %d holds %d voxels, its table entry says %d', x, slab_count, slab_expected)
    end
  end
  g.color_count = count

  local sealed = voxel_grid.fill_enclosed(g)
  g.pivot_x, g.pivot_y, g.pivot_z = header.pivot_x, header.pivot_y, header.pivot_z
  g.voxel_count = count + sealed
  return g
end

return kv6

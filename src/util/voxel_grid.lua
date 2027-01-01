-- A box of voxels, the structure both voxel file formats are parsed into.
--
-- Coordinates are voxel indices from 0 in the file's own axes: X across, Y
-- along, Z pointing DOWN (z = 0 is the top layer).
--
-- Solidity is one bit per voxel. Colours exist only for the voxels the file
-- stores one for (those with a face in the open), kept column by column:
--
--   grid.size_x, size_y, size_z   dimensions in voxels
--   grid.words                    32-bit words per column (ceil(size_z / 32))
--   grid.bits                     int32_t[size_x * size_y * words]; bit z of
--                                 column (y * size_x + x) is set when solid
--   grid.color_first              int32_t[columns + 1]; the coloured voxels of
--                                 column c are entries color_first[c] up to
--                                 color_first[c + 1] - 1, z rising
--   grid.color_z                  uint16_t[color_count]
--   grid.color_rgb                uint32_t[color_count], 0xRRGGBB
--   grid.color_count              number of coloured voxels
--
-- Each buffer is only ever accessed through its own element type.
--
-- A value read from an 8- or 16-bit buffer must never be used directly as the
-- bound of a numeric `for`: with both bounds taken that way the JIT compiler
-- runs the loop too many times (seen on LuaJIT 2.1, arm64). Loop over Lua
-- numbers or 32-bit entries, as the code here does.

local ffi = require 'ffi'
local bit = require 'bit'

local band, bor, lshift, rshift = bit.band, bit.bor, bit.lshift, bit.rshift
local floor = math.floor

local grid = {}

-- Most voxels a grid may hold: the volume of a 512 x 512 x 64 map.
grid.MAX_CELLS = 512 * 512 * 64

local function whole(n)
  return type(n) == 'number' and n == floor(n)
end

-- An all-air grid with room for `color_capacity` coloured voxels.
function grid.new(size_x, size_y, size_z, color_capacity)
  if not (whole(size_x) and whole(size_y) and whole(size_z)) or size_x < 1 or size_y < 1 or size_z < 1 then
    error(('voxel grid: invalid size %s x %s x %s'):format(tostring(size_x), tostring(size_y), tostring(size_z)), 2)
  end
  if size_x * size_y * size_z > grid.MAX_CELLS then
    error(('voxel grid: %d x %d x %d is more than the %d voxels supported'):format(
      size_x, size_y, size_z, grid.MAX_CELLS), 2)
  end
  local words = rshift(size_z + 31, 5)
  local columns = size_x * size_y
  color_capacity = color_capacity or 0
  return {
    size_x = size_x,
    size_y = size_y,
    size_z = size_z,
    words = words,
    bits = ffi.new('int32_t[?]', columns * words),
    color_first = ffi.new('int32_t[?]', columns + 1),
    color_z = ffi.new('uint16_t[?]', color_capacity > 0 and color_capacity or 1),
    color_rgb = ffi.new('uint32_t[?]', color_capacity > 0 and color_capacity or 1),
    color_capacity = color_capacity,
    color_count = 0,
  }
end

function grid.inside(g, x, y, z)
  return x >= 0 and y >= 0 and z >= 0 and x < g.size_x and y < g.size_y and z < g.size_z
end

-- Is the voxel solid? Everything outside the grid is air.
function grid.solid(g, x, y, z)
  if x < 0 or y < 0 or z < 0 or x >= g.size_x or y >= g.size_y or z >= g.size_z then
    return false
  end
  return band(g.bits[(y * g.size_x + x) * g.words + rshift(z, 5)], lshift(1, z)) ~= 0
end

function grid.set_solid(g, x, y, z)
  if not grid.inside(g, x, y, z) then
    error(('voxel grid: %d %d %d is outside %d x %d x %d'):format(x, y, z, g.size_x, g.size_y, g.size_z), 2)
  end
  local index = (y * g.size_x + x) * g.words + rshift(z, 5)
  g.bits[index] = bor(g.bits[index], lshift(1, z))
end

-- Makes room for at least `needed` coloured voxels, keeping those present.
function grid.reserve_colors(g, needed)
  if needed <= g.color_capacity then
    return
  end
  local capacity = g.color_capacity > 0 and g.color_capacity or 1024
  while capacity < needed do
    capacity = capacity * 2
  end
  local z = ffi.new('uint16_t[?]', capacity)
  local rgb = ffi.new('uint32_t[?]', capacity)
  ffi.copy(z, g.color_z, g.color_count * 2)
  ffi.copy(rgb, g.color_rgb, g.color_count * 4)
  g.color_z, g.color_rgb, g.color_capacity = z, rgb, capacity
end

-- Colour of a voxel as 0xRRGGBB, or nil when the grid holds none for it (air,
-- or a solid voxel the file keeps no colour for).
function grid.color(g, x, y, z)
  if x < 0 or y < 0 or x >= g.size_x or y >= g.size_y then
    return nil
  end
  local column = y * g.size_x + x
  local color_z = g.color_z
  for index = g.color_first[column], g.color_first[column + 1] - 1 do
    local at = color_z[index]
    if at == z then
      return g.color_rgb[index]
    elseif at > z then
      return nil
    end
  end
  return nil
end

local function popcount(word)
  word = word - band(rshift(word, 1), 0x55555555)
  word = band(word, 0x33333333) + band(rshift(word, 2), 0x33333333)
  word = band(word + rshift(word, 4), 0x0f0f0f0f)
  return rshift(word * 0x01010101, 24)
end

-- Number of set bits in a 32-bit word.
local function bits_set(word)
  local low = popcount(band(word, 0xffff))
  local high = popcount(band(rshift(word, 16), 0xffff))
  return low + high
end

function grid.count_solid(g)
  local total = 0
  local bits = g.bits
  for index = 0, g.size_x * g.size_y * g.words - 1 do
    local word = bits[index]
    if word ~= 0 then
      total = total + bits_set(word)
    end
  end
  return total
end

-- Number of solid voxels with at least one face against air (the edge of the
-- grid counts as air).
function grid.count_surface(g)
  local total = 0
  local solid = grid.solid
  for y = 0, g.size_y - 1 do
    for x = 0, g.size_x - 1 do
      for z = 0, g.size_z - 1 do
        if solid(g, x, y, z) and not (solid(g, x - 1, y, z) and solid(g, x + 1, y, z)
            and solid(g, x, y - 1, z) and solid(g, x, y + 1, z)
            and solid(g, x, y, z - 1) and solid(g, x, y, z + 1)) then
          total = total + 1
        end
      end
    end
  end
  return total
end

-- Turns air that no path connects to the outside of the grid into solid
-- voxels. Files that store only a shell of surface voxels need this to read
-- back as the solid shape they describe.
function grid.fill_enclosed(g)
  local size_x, size_y, size_z = g.size_x, g.size_y, g.size_z
  local cells = size_x * size_y * size_z
  local solid = grid.solid
  local seen = ffi.new('uint8_t[?]', cells)
  local stack = ffi.new('int32_t[?]', cells)
  local top = 0

  for y = 0, size_y - 1 do
    for x = 0, size_x - 1 do
      local base = (y * size_x + x) * size_z
      local edge_column = x == 0 or y == 0 or x == size_x - 1 or y == size_y - 1
      for z = 0, size_z - 1 do
        if solid(g, x, y, z) then
          seen[base + z] = 1
        elseif edge_column or z == 0 or z == size_z - 1 then
          seen[base + z] = 1
          stack[top] = base + z
          top = top + 1
        end
      end
    end
  end

  local row = size_x * size_z
  while top > 0 do
    top = top - 1
    local cell = stack[top]
    local z = cell % size_z
    local column = (cell - z) / size_z
    local x = column % size_x
    local y = (column - x) / size_x
    if x > 0 and seen[cell - size_z] == 0 then
      seen[cell - size_z] = 1
      stack[top] = cell - size_z
      top = top + 1
    end
    if x < size_x - 1 and seen[cell + size_z] == 0 then
      seen[cell + size_z] = 1
      stack[top] = cell + size_z
      top = top + 1
    end
    if y > 0 and seen[cell - row] == 0 then
      seen[cell - row] = 1
      stack[top] = cell - row
      top = top + 1
    end
    if y < size_y - 1 and seen[cell + row] == 0 then
      seen[cell + row] = 1
      stack[top] = cell + row
      top = top + 1
    end
    if z > 0 and seen[cell - 1] == 0 then
      seen[cell - 1] = 1
      stack[top] = cell - 1
      top = top + 1
    end
    if z < size_z - 1 and seen[cell + 1] == 0 then
      seen[cell + 1] = 1
      stack[top] = cell + 1
      top = top + 1
    end
  end

  local filled = 0
  for y = 0, size_y - 1 do
    for x = 0, size_x - 1 do
      local base = (y * size_x + x) * size_z
      for z = 0, size_z - 1 do
        if seen[base + z] == 0 then
          grid.set_solid(g, x, y, z)
          filled = filled + 1
        end
      end
    end
  end
  return filled
end

return grid

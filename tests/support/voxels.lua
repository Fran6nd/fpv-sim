-- Voxel data for specs: grids built from a rule, and .vxl bytes built span by
-- span, so a spec states the shape it needs instead of shipping a file.

local voxel_grid = require 'src.util.voxel_grid'

local voxels = {}

local MAP_SIZE = 512

-- A grid where is_solid(x, y, z) decides each voxel. color_of(x, y, z), when
-- given, returns the colour of a solid voxel or nil for none.
function voxels.grid(size_x, size_y, size_z, is_solid, color_of)
  local g = voxel_grid.new(size_x, size_y, size_z)
  for y = 0, size_y - 1 do
    for x = 0, size_x - 1 do
      g.color_first[y * size_x + x] = g.color_count
      for z = 0, size_z - 1 do
        if is_solid(x, y, z) then
          voxel_grid.set_solid(g, x, y, z)
          local color = color_of and color_of(x, y, z)
          if color then
            voxel_grid.reserve_colors(g, g.color_count + 1)
            g.color_z[g.color_count] = z
            g.color_rgb[g.color_count] = color
            g.color_count = g.color_count + 1
          end
        end
      end
    end
  end
  g.color_first[size_x * size_y] = g.color_count
  return g
end

-- A solid box of one colour, as a parsed KV6 model with its pivot at `pivot`
-- (voxels from the corner; the middle when nil).
function voxels.model_box(size_x, size_y, size_z, color, pivot)
  local g = voxels.grid(size_x, size_y, size_z,
    function() return true end,
    function() return color end)
  pivot = pivot or { size_x / 2, size_y / 2, size_z / 2 }
  g.pivot_x, g.pivot_y, g.pivot_z = pivot[1], pivot[2], pivot[3]
  g.voxel_count = size_x * size_y * size_z
  return g
end

local function color_bytes(rgb)
  return string.char(rgb % 256, math.floor(rgb / 256) % 256, math.floor(rgb / 65536), 0x7f)
end

-- One column of a .vxl file. Each span is
--   { air = z, start = z, top = { colours }, bottom = { colours } }
-- with colours as 0xRRGGBB; the last span must have no bottom.
function voxels.column(spans)
  local parts = {}
  for index, span in ipairs(spans) do
    local top, bottom = span.top or {}, span.bottom or {}
    local words = index == #spans and 0 or 1 + #top + #bottom
    parts[#parts + 1] = string.char(words, span.start, span.start + #top - 1, span.air)
    for _, rgb in ipairs(top) do parts[#parts + 1] = color_bytes(rgb) end
    for _, rgb in ipairs(bottom) do parts[#parts + 1] = color_bytes(rgb) end
  end
  return table.concat(parts)
end

-- A column that is solid from `top` down, its top voxel coloured.
function voxels.ground_column(top, rgb)
  return voxels.column({ { air = 0, start = top, top = { rgb } } })
end

-- The bytes of a whole map: `default` for every column except those listed in
-- `special`, a table of { x = , y = , column = } entries.
function voxels.map_bytes(default, special)
  local by_index = {}
  for _, entry in ipairs(special or {}) do
    by_index[entry.y * MAP_SIZE + entry.x] = entry.column
  end
  local parts = {}
  local run = 0
  for index = 0, MAP_SIZE * MAP_SIZE - 1 do
    local column = by_index[index]
    if column then
      parts[#parts + 1] = default:rep(run)
      parts[#parts + 1] = column
      run = 0
    else
      run = run + 1
    end
  end
  parts[#parts + 1] = default:rep(run)
  return table.concat(parts)
end

return voxels

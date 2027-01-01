-- Triangle meshes from voxel grids (KV6 models, chunks of VXL maps). Pure Lua:
-- it produces buffers, the renderer turns them into engine meshes.
--
-- Only faces between a solid voxel and air are produced, and coplanar
-- neighbouring faces of the same colour are merged into one rectangle.
--
-- Axes: grid X -> world X, grid Y -> world Z, grid Z (down) -> world -Y, the
-- same mapping the terrain uses, so a map's top is up. Positions are metres.
--
-- A mesh is a table:
--   vertices        FFI array of vertices, 28 bytes each, no padding:
--                     float   x, y, z        position
--                     float   nx, ny, nz     unit normal
--                     uint8   r, g, b, a     colour, a always 255
--   vertex_count    vertices used (4 per rectangle; the array may be longer)
--   indices         FFI array of uint32_t, 6 per rectangle (two triangles,
--                   counter-clockwise seen from outside)
--   index_count     indices used
--   quad_count      rectangles
--   triangle_count  index_count / 3
--
-- voxel_mesh.FORMAT is the matching vertex format for lovr.graphics.newMesh;
-- voxel_mesh.vertex_data(mesh) and voxel_mesh.index_data(mesh) return exactly
-- the used part of each buffer as a string, ready to wrap in a Blob.

local ffi = require 'ffi'
local voxel_grid = require 'src.util.voxel_grid'
local vxl = require 'src.util.vxl'

local voxel_mesh = {}

voxel_mesh.VERTEX_BYTES = 28
voxel_mesh.FORMAT = {
  { 'VertexPosition', 'vec3' },
  { 'VertexNormal', 'vec3' },
  { 'VertexColor', 'un8x4' },
}

local vertex_array = ffi.typeof('struct { float x, y, z, nx, ny, nz; uint8_t r, g, b, a; }[?]')
local index_array = ffi.typeof('uint32_t[?]')
local mask_array = ffi.typeof('int32_t[?]')

local solid, color_of = voxel_grid.solid, voxel_grid.color
local floor = math.floor

---------------------------------------------------------------------------------
-- Output buffers
---------------------------------------------------------------------------------

local function new_builder()
  local capacity = 256
  return {
    capacity = capacity,
    quads = 0,
    vertices = vertex_array(capacity * 4),
    indices = index_array(capacity * 6),
  }
end

local function grow(builder)
  local capacity = builder.capacity * 2
  local vertices = vertex_array(capacity * 4)
  local indices = index_array(capacity * 6)
  ffi.copy(vertices, builder.vertices, builder.quads * 4 * voxel_mesh.VERTEX_BYTES)
  ffi.copy(indices, builder.indices, builder.quads * 6 * 4)
  builder.vertices, builder.indices, builder.capacity = vertices, indices, capacity
end

local function put_vertex(vertex, x, y, z, nx, ny, nz, red, green, blue)
  vertex.x, vertex.y, vertex.z = x, y, z
  vertex.nx, vertex.ny, vertex.nz = nx, ny, nz
  vertex.r, vertex.g, vertex.b, vertex.a = red, green, blue, 255
end

---------------------------------------------------------------------------------
-- Faces
---------------------------------------------------------------------------------

-- Grid coordinates of the point at `i` along `axis` and (u, v) across it. The
-- in-plane axes are (y, z) for x, (x, z) for y and (x, y) for z.
local function point(axis, i, u, v)
  if axis == 1 then
    return i, u, v
  elseif axis == 2 then
    return u, i, v
  end
  return u, v, i
end

-- A grid direction or offset in world axes.
local function to_world(gx, gy, gz)
  return gx, -gz, gy
end

-- Does walking a rectangle's corners as (u0,v0) (u1,v0) (u1,v1) (u0,v1) turn
-- counter-clockwise around the world normal of the face (axis, side)?
local function winds_outward(axis, side)
  local ux, uy, uz = to_world(point(axis, 0, 1, 0))
  local vx, vy, vz = to_world(point(axis, 0, 0, 1))
  local nx, ny, nz = to_world(point(axis, side, 0, 0))
  local cx, cy, cz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
  return cx * nx + cy * ny + cz * nz > 0
end

-- job: the grid, its region and placement; see build().
local function emit_quad(job, axis, side, plane, u0, v0, u1, v1, rgb)
  local builder = job.builder
  if builder.quads == builder.capacity then
    grow(builder)
  end
  local scale, ox, oy, oz = job.scale, job.offset_x, job.offset_y, job.offset_z
  local nx, ny, nz = to_world(point(axis, side, 0, 0))
  local red = floor(rgb / 65536)
  local green = floor(rgb / 256) % 256
  local blue = rgb % 256

  -- Second and fourth corner trade places when the natural order would face
  -- inward.
  local au, av, bu, bv = u1, v0, u0, v1
  if not job.outward[axis][side] then
    au, av, bu, bv = u0, v1, u1, v0
  end

  local first = builder.quads * 4
  local vertices = builder.vertices
  local gx, gy, gz = point(axis, plane, u0, v0)
  put_vertex(vertices[first], (gx - ox) * scale, (oz - gz) * scale, (gy - oy) * scale, nx, ny, nz, red, green, blue)
  gx, gy, gz = point(axis, plane, au, av)
  put_vertex(vertices[first + 1], (gx - ox) * scale, (oz - gz) * scale, (gy - oy) * scale, nx, ny, nz, red, green, blue)
  gx, gy, gz = point(axis, plane, u1, v1)
  put_vertex(vertices[first + 2], (gx - ox) * scale, (oz - gz) * scale, (gy - oy) * scale, nx, ny, nz, red, green, blue)
  gx, gy, gz = point(axis, plane, bu, bv)
  put_vertex(vertices[first + 3], (gx - ox) * scale, (oz - gz) * scale, (gy - oy) * scale, nx, ny, nz, red, green, blue)

  local at = builder.quads * 6
  local indices = builder.indices
  indices[at], indices[at + 1], indices[at + 2] = first, first + 1, first + 2
  indices[at + 3], indices[at + 4], indices[at + 5] = first, first + 2, first + 3
  builder.quads = builder.quads + 1
end

-- Fills `mask` with colour + 1 for every voxel of slice `i` that shows its
-- (axis, side) face, 0 elsewhere. Returns true when any face shows.
local function fill_mask(job, mask, axis, side, i, u_low, u_count, v_low, v_count)
  local g, fallback = job.grid, job.fallback
  local any = false
  for v = 0, v_count - 1 do
    for u = 0, u_count - 1 do
      local x, y, z = point(axis, i, u_low + u, v_low + v)
      local value = 0
      if solid(g, x, y, z) then
        local bx, by, bz = point(axis, i + side, u_low + u, v_low + v)
        if not solid(g, bx, by, bz) then
          value = (color_of(g, x, y, z) or fallback) + 1
          any = true
        end
      end
      mask[v * u_count + u] = value
    end
  end
  return any
end

-- Covers the non-zero cells of the mask with rectangles of one value each.
local function merge_mask(job, mask, axis, side, plane, u_low, u_count, v_low, v_count)
  for v = 0, v_count - 1 do
    local u = 0
    while u < u_count do
      local value = mask[v * u_count + u]
      if value == 0 then
        u = u + 1
      else
        local width = 1
        while u + width < u_count and mask[v * u_count + u + width] == value do
          width = width + 1
        end
        local height = 1
        local grows = true
        while grows and v + height < v_count do
          local row = (v + height) * u_count + u
          for offset = 0, width - 1 do
            if mask[row + offset] ~= value then
              grows = false
              break
            end
          end
          if grows then
            height = height + 1
          end
        end
        for row = v, v + height - 1 do
          for column = u, u + width - 1 do
            mask[row * u_count + column] = 0
          end
        end
        emit_quad(job, axis, side, plane, u_low + u, v_low + v, u_low + u + width, v_low + v + height, value - 1)
        u = u + width
      end
    end
  end
end

local OUTWARD = {}
for axis = 1, 3 do
  OUTWARD[axis] = { [-1] = winds_outward(axis, -1), [1] = winds_outward(axis, 1) }
end

-- Meshes the voxels low..high (inclusive, grid indices) of a grid. Neighbours
-- outside that box still hide faces, so chunks of one grid fit together
-- without inner walls. A grid point p lands at (p - offset) * scale in the
-- mapped axes.
local function build(g, low, high, scale, offset_x, offset_y, offset_z, fallback)
  local job = {
    grid = g,
    builder = new_builder(),
    scale = scale,
    offset_x = offset_x, offset_y = offset_y, offset_z = offset_z,
    fallback = fallback,
    outward = OUTWARD,
  }
  for axis = 1, 3 do
    local u_axis = axis == 1 and 2 or 1
    local v_axis = axis == 3 and 2 or 3
    local u_low, v_low = low[u_axis], low[v_axis]
    local u_count = high[u_axis] - u_low + 1
    local v_count = high[v_axis] - v_low + 1
    local mask = mask_array(u_count * v_count)
    for i = low[axis], high[axis] do
      if fill_mask(job, mask, axis, -1, i, u_low, u_count, v_low, v_count) then
        merge_mask(job, mask, axis, -1, i, u_low, u_count, v_low, v_count)
      end
      if fill_mask(job, mask, axis, 1, i, u_low, u_count, v_low, v_count) then
        merge_mask(job, mask, axis, 1, i + 1, u_low, u_count, v_low, v_count)
      end
    end
  end

  local builder = job.builder
  return {
    vertices = builder.vertices,
    vertex_count = builder.quads * 4,
    indices = builder.indices,
    index_count = builder.quads * 6,
    quad_count = builder.quads,
    triangle_count = builder.quads * 2,
  }
end

local function check_scale(voxel_size)
  if type(voxel_size) ~= 'number' or not (voxel_size > 0) or voxel_size == math.huge then
    error(('voxel mesh: voxel_size must be a positive number, got %s'):format(tostring(voxel_size)), 3)
  end
end

---------------------------------------------------------------------------------
-- Public
---------------------------------------------------------------------------------

-- Mesh of a whole KV6 model (as src/util/kv6.lua parses it), centred on its
-- pivot: the pivot is at the mesh's origin.
function voxel_mesh.from_model(model, voxel_size)
  check_scale(voxel_size)
  if type(model) ~= 'table' or not model.bits or not model.pivot_x then
    error('voxel mesh: from_model expects a parsed KV6 model', 2)
  end
  return build(model,
    { 0, 0, 0 }, { model.size_x - 1, model.size_y - 1, model.size_z - 1 },
    voxel_size, model.pivot_x, model.pivot_y, model.pivot_z, vxl.INTERIOR_COLOR)
end

-- Mesh of the columns x0..x1, y0..y1 (inclusive, voxel indices) of a map (as
-- src/util/vxl.lua parses it), over its whole depth. Positions are relative to
-- the map's corner (0, 0, 0), the point a terrain's `origin` places in the
-- world, so drawing every chunk at that origin assembles the map.
function voxel_mesh.from_map(map, voxel_size, x0, y0, x1, y1)
  check_scale(voxel_size)
  if type(map) ~= 'table' or not map.bits then
    error('voxel mesh: from_map expects a parsed voxel map', 2)
  end
  for _, value in ipairs({ x0, y0, x1, y1 }) do
    if type(value) ~= 'number' or value ~= floor(value) then
      error('voxel mesh: from_map expects whole column indices x0, y0, x1, y1', 2)
    end
  end
  if x0 < 0 or y0 < 0 or x1 >= map.size_x or y1 >= map.size_y or x0 > x1 or y0 > y1 then
    error(('voxel mesh: columns %d..%d, %d..%d are not inside the %d x %d map'):format(
      x0, x1, y0, y1, map.size_x, map.size_y), 2)
  end
  return build(map, { x0, y0, 0 }, { x1, y1, map.size_z - 1 }, voxel_size, 0, 0, 0, vxl.INTERIOR_COLOR)
end

-- The used vertices as a string of vertex_count * 28 bytes.
function voxel_mesh.vertex_data(mesh)
  return ffi.string(mesh.vertices, mesh.vertex_count * voxel_mesh.VERTEX_BYTES)
end

-- The used indices as a string of index_count * 4 bytes (uint32, host order).
function voxel_mesh.index_data(mesh)
  return ffi.string(mesh.indices, mesh.index_count * 4)
end

return voxel_mesh

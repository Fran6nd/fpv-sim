-- Voxel terrain the simulation collides with: a parsed voxel map placed in the
-- world. Pure and deterministic; the queries allocate nothing.
--
-- Placement: voxels are cubes of `voxel_size` metres and `origin` is the world
-- position of the map's corner (0, 0, 0), which is the TOP corner because the
-- map's Z points down:
--
--   world x = origin.x + map x * voxel_size
--   world z = origin.z + map y * voxel_size
--   world y = origin.y - map z * voxel_size
--
-- So the map spans world y from origin.y - size_z * voxel_size up to origin.y.
-- Everything outside the map is air.
--
-- Collision limits (terrain.move_sphere): the move of one tick is walked in
-- steps of at most half the smaller of the sphere's radius and a voxel, up to
-- MAX_STEPS steps. Within that a sphere cannot pass through terrain, not even a
-- wall one voxel thick. A longer move is still walked in MAX_STEPS steps, each
-- longer, and stays safe as long as a step is below radius + wall thickness.

local bit = require 'bit'
local config = require 'src.util.config'
local files = require 'src.util.files'
local vxl = require 'src.util.vxl'

local band, lshift, rshift = bit.band, bit.lshift, bit.rshift
local floor, ceil, sqrt, huge = math.floor, math.ceil, math.sqrt, math.huge

local terrain = {}

-- Most steps one move is walked in.
terrain.MAX_STEPS = 32
-- Step length as a fraction of min(radius, voxel size).
terrain.STEP_FRACTION = 0.5

local MAX_STEPS, STEP_FRACTION = terrain.MAX_STEPS, terrain.STEP_FRACTION
-- Most voxels a sphere is pushed out of during one step.
local MAX_CONTACTS = 6
-- Penetration below this, in voxels, is not a contact; it keeps a sphere that
-- was just pushed out from being detected again through rounding.
local CONTACT_SLOP = 1e-9

local MAP_SCHEMA = {
  file = 'string',
  voxel_size = 'number',
  origin = { x = 'number', y = 'number', z = 'number' },
}

-- map: a voxel grid (src/util/voxel_grid.lua), as the map parser returns.
-- placement: { voxel_size = metres, origin = { x, y, z named fields } }.
function terrain.new(map, placement)
  if type(map) ~= 'table' or not map.bits then
    error('terrain: expected a parsed voxel map', 2)
  end
  local size = placement.voxel_size
  local origin = placement.origin
  if type(size) ~= 'number' or not (size > 0) or size == huge then
    error(('terrain: voxel_size must be a positive number, got %s'):format(tostring(size)), 2)
  end
  if type(origin) ~= 'table' or type(origin.x) ~= 'number' or type(origin.y) ~= 'number'
      or type(origin.z) ~= 'number' then
    error('terrain: origin must be a table with numbers x, y and z', 2)
  end

  local t = {
    map = map,
    bits = map.bits,
    words = map.words,
    size_x = map.size_x,
    size_y = map.size_y,
    size_z = map.size_z,
    voxel_size = size,
    inverse_size = 1 / size,
    origin_x = origin.x,
    origin_y = origin.y,
    origin_z = origin.z,
    -- Smallest z holding a solid voxel anywhere: nothing is above that level.
    highest = map.size_z,
  }

  local bits, words = map.bits, map.words
  local highest = map.size_z
  for column = 0, map.size_x * map.size_y - 1 do
    local z = 0
    while z < highest do
      if band(bits[column * words + rshift(z, 5)], lshift(1, z)) ~= 0 then
        highest = z
      end
      z = z + 1
    end
  end
  t.highest = highest
  return t
end

-- Loads the map a mode's data names:
--   map = { file = 'assets/maps/<name>.vxl', voxel_size = 0.5, origin = { x = 0, y = 32, z = 0 } }
-- source: name of the data file, for error messages.
function terrain.load(map_config, source)
  config.validate(source, map_config, MAP_SCHEMA, 'map.')
  local ok, result = pcall(function()
    return terrain.new(vxl.parse(files.read(map_config.file)), map_config)
  end)
  if not ok then
    error(("config %s: cannot load map '%s': %s"):format(source, map_config.file, tostring(result)), 0)
  end
  result.file = map_config.file
  return result
end

-- Solidity by voxel index; outside the map is air.
local function cell(t, ix, iy, iz)
  if ix < 0 or iy < 0 or iz < 0 or ix >= t.size_x or iy >= t.size_y or iz >= t.size_z then
    return false
  end
  return band(t.bits[(iy * t.size_x + ix) * t.words + rshift(iz, 5)], lshift(1, iz)) ~= 0
end

-- Is the world point inside a solid voxel?
function terrain.solid(t, x, y, z)
  local inverse = t.inverse_size
  return cell(t,
    floor((x - t.origin_x) * inverse),
    floor((z - t.origin_z) * inverse),
    floor((t.origin_y - y) * inverse))
end

-- World height (y) of the top face of the first solid voxel at or below
-- `from_y` in the column under the point, or of the highest solid voxel when
-- `from_y` is nil. Returns nil when there is none (an empty column, or a point
-- beside the map).
function terrain.height(t, x, z, from_y)
  local inverse = t.inverse_size
  local ix = floor((x - t.origin_x) * inverse)
  local iy = floor((z - t.origin_z) * inverse)
  if ix < 0 or iy < 0 or ix >= t.size_x or iy >= t.size_y then
    return nil
  end
  local iz = t.highest
  if from_y then
    local start = floor((t.origin_y - from_y) * inverse)
    if start > iz then
      iz = start
    end
  end
  while iz < t.size_z do
    if cell(t, ix, iy, iz) then
      return t.origin_y - iz * t.voxel_size
    end
    iz = iz + 1
  end
  return nil
end

---------------------------------------------------------------------------------
-- Moving sphere
---------------------------------------------------------------------------------

-- Everything below works in map space: unit voxels, x = world x, y = world z,
-- z = world down.

-- For a centre inside the solid voxel (ix, iy, iz): the nearest face that has
-- air behind it. Returns the axis (1 x, 2 y, 3 z), the side (-1 or 1) and the
-- distance to that face; axis 0 when the voxel is walled in on every side.
local function nearest_open_face(t, ix, iy, iz, px, py, pz)
  local axis, side, best = 0, 0, huge
  local distance = pz - iz
  if distance < best and not cell(t, ix, iy, iz - 1) then
    axis, side, best = 3, -1, distance
  end
  distance = px - ix
  if distance < best and not cell(t, ix - 1, iy, iz) then
    axis, side, best = 1, -1, distance
  end
  distance = ix + 1 - px
  if distance < best and not cell(t, ix + 1, iy, iz) then
    axis, side, best = 1, 1, distance
  end
  distance = py - iy
  if distance < best and not cell(t, ix, iy - 1, iz) then
    axis, side, best = 2, -1, distance
  end
  distance = iy + 1 - py
  if distance < best and not cell(t, ix, iy + 1, iz) then
    axis, side, best = 2, 1, distance
  end
  distance = iz + 1 - pz
  if distance < best and not cell(t, ix, iy, iz + 1) then
    axis, side, best = 3, 1, distance
  end
  return axis, side, best
end

-- Moves a sphere from (x0, y0, z0) to (x1, y1, z1), world coordinates, keeping
-- it out of the terrain: where it would enter a solid voxel it is pushed back
-- out, it loses the part of its velocity that points into the surface, and the
-- rest of the move slides along that surface.
--
-- Results go into `out`, a table the caller owns and reuses:
--   out.hit           true when the sphere touched terrain
--   out.x, y, z       where the sphere ends up
--   out.vx, vy, vz    its velocity afterwards
--   out.nx, ny, nz    unit normal of the surface it hit hardest (0 when none)
--   out.speed         speed into that surface at contact, >= 0: what a crash
--                     is judged by
-- With no contact the end point and the velocity are returned untouched.
function terrain.move_sphere(t, out, x0, y0, z0, x1, y1, z1, radius, vx, vy, vz)
  out.hit = false
  out.x, out.y, out.z = x1, y1, z1
  out.vx, out.vy, out.vz = vx, vy, vz
  out.nx, out.ny, out.nz = 0, 0, 0
  out.speed = 0

  local inverse = t.inverse_size
  local r = radius * inverse
  local px = (x0 - t.origin_x) * inverse
  local py = (z0 - t.origin_z) * inverse
  local pz = (t.origin_y - y0) * inverse
  local ex = (x1 - t.origin_x) * inverse
  local ey = (z1 - t.origin_z) * inverse
  local ez = (t.origin_y - y1) * inverse

  -- Nothing to hit when the whole move stays above the highest voxel, below
  -- the map or beside it.
  local size_x, size_y, size_z = t.size_x, t.size_y, t.size_z
  if (pz + r < t.highest and ez + r < t.highest) or (pz - r > size_z and ez - r > size_z)
      or (px + r < 0 and ex + r < 0) or (px - r > size_x and ex - r > size_x)
      or (py + r < 0 and ey + r < 0) or (py - r > size_y and ey - r > size_y) then
    return
  end

  local dx, dy, dz = ex - px, ey - py, ez - pz
  local length = sqrt(dx * dx + dy * dy + dz * dz)
  local steps = ceil(length / ((r < 1 and r or 1) * STEP_FRACTION))
  if steps < 1 then
    steps = 1
  elseif steps > MAX_STEPS then
    steps = MAX_STEPS
  end
  dx, dy, dz = dx / steps, dy / steps, dz / steps

  -- Velocity in map axes.
  local wx, wy, wz = vx, vz, -vy
  local hit = false
  local speed, hx, hy, hz = -1, 0, 0, 0
  local limit = r * r - CONTACT_SLOP

  for _ = 1, steps do
    px, py, pz = px + dx, py + dy, pz + dz
    for _ = 1, MAX_CONTACTS do
      -- The voxel the sphere is deepest in: the one whose nearest point is
      -- closest to the centre.
      local nearest = limit
      local cx, cy, cz = 0, 0, 0
      local inside, bx, by, bz = false, 0, 0, 0
      for iz = floor(pz - r), floor(pz + r) do
        for iy = floor(py - r), floor(py + r) do
          for ix = floor(px - r), floor(px + r) do
            if cell(t, ix, iy, iz) then
              local qx = px < ix and ix or (px > ix + 1 and ix + 1 or px)
              local qy = py < iy and iy or (py > iy + 1 and iy + 1 or py)
              local qz = pz < iz and iz or (pz > iz + 1 and iz + 1 or pz)
              local ox, oy, oz = px - qx, py - qy, pz - qz
              local squared = ox * ox + oy * oy + oz * oz
              if squared < nearest then
                nearest = squared
                cx, cy, cz = qx, qy, qz
                inside = squared == 0
                bx, by, bz = ix, iy, iz
              end
            end
          end
        end
      end
      if nearest >= limit then
        break
      end

      local nx, ny, nz
      if inside then
        -- The centre itself is in a voxel: leave through its nearest open
        -- face, or straight up through the column when it has none.
        local axis, side = nearest_open_face(t, bx, by, bz, px, py, pz)
        nx, ny, nz = 0, 0, 0
        if axis == 1 then
          nx = side
          px = (side < 0 and bx or bx + 1) + side * r
        elseif axis == 2 then
          ny = side
          py = (side < 0 and by or by + 1) + side * r
        elseif axis == 3 then
          nz = side
          pz = (side < 0 and bz or bz + 1) + side * r
        else
          local top = bz
          while cell(t, bx, by, top - 1) do
            top = top - 1
          end
          nz = -1
          pz = top - r
        end
      else
        local distance = sqrt(nearest)
        nx, ny, nz = (px - cx) / distance, (py - cy) / distance, (pz - cz) / distance
        local depth = r - distance
        px, py, pz = px + nx * depth, py + ny * depth, pz + nz * depth
      end

      hit = true
      local into = -(wx * nx + wy * ny + wz * nz)
      if into > speed then
        speed, hx, hy, hz = into, nx, ny, nz
      end
      if into > 0 then
        wx, wy, wz = wx + nx * into, wy + ny * into, wz + nz * into
      end
      local along = dx * nx + dy * ny + dz * nz
      if along < 0 then
        dx, dy, dz = dx - nx * along, dy - ny * along, dz - nz * along
      end
    end
  end

  if not hit then
    return
  end
  local size = t.voxel_size
  out.hit = true
  out.x = t.origin_x + px * size
  out.y = t.origin_y - pz * size
  out.z = t.origin_z + py * size
  out.vx, out.vy, out.vz = wx, -wz, wy
  out.nx, out.ny, out.nz = hx, -hz, hy
  out.speed = speed > 0 and speed or 0
end

---------------------------------------------------------------------------------
-- Ray cast
---------------------------------------------------------------------------------

-- First solid voxel on the segment from (x0, y0, z0) to (x1, y1, z1), world
-- coordinates. Returns the fraction of the segment at which it is reached
-- (0..1) and the unit normal of the face entered, or nil when the segment is
-- clear. A segment that starts inside a solid voxel returns 0 and a zero
-- normal.
function terrain.raycast(t, x0, y0, z0, x1, y1, z1)
  local inverse = t.inverse_size
  local px = (x0 - t.origin_x) * inverse
  local py = (z0 - t.origin_z) * inverse
  local pz = (t.origin_y - y0) * inverse
  local dx = (x1 - x0) * inverse
  local dy = (z1 - z0) * inverse
  local dz = (y0 - y1) * inverse
  local size_x, size_y, size_z = t.size_x, t.size_y, t.size_z

  -- Clip the segment to the map's box; `axis` and `side` track the face of the
  -- voxel boundary crossed last (side is the direction of travel).
  local enter, leave = 0, 1
  local axis, side = 0, 0
  if dx ~= 0 then
    local a, b = -px / dx, (size_x - px) / dx
    if a > b then a, b = b, a end
    if a > enter then enter, axis, side = a, 1, dx > 0 and 1 or -1 end
    if b < leave then leave = b end
  elseif px < 0 or px >= size_x then
    return nil
  end
  if dy ~= 0 then
    local a, b = -py / dy, (size_y - py) / dy
    if a > b then a, b = b, a end
    if a > enter then enter, axis, side = a, 2, dy > 0 and 1 or -1 end
    if b < leave then leave = b end
  elseif py < 0 or py >= size_y then
    return nil
  end
  if dz ~= 0 then
    local a, b = -pz / dz, (size_z - pz) / dz
    if a > b then a, b = b, a end
    if a > enter then enter, axis, side = a, 3, dz > 0 and 1 or -1 end
    if b < leave then leave = b end
  elseif pz < 0 or pz >= size_z then
    return nil
  end
  if enter > leave then
    return nil
  end

  local sx, sy, sz = px + dx * enter, py + dy * enter, pz + dz * enter
  local ix, iy, iz = floor(sx), floor(sy), floor(sz)
  -- A start on the far faces of the box belongs to the last voxel.
  if ix < 0 then ix = 0 elseif ix >= size_x then ix = size_x - 1 end
  if iy < 0 then iy = 0 elseif iy >= size_y then iy = size_y - 1 end
  if iz < 0 then iz = 0 elseif iz >= size_z then iz = size_z - 1 end

  local step_x = dx > 0 and 1 or -1
  local step_y = dy > 0 and 1 or -1
  local step_z = dz > 0 and 1 or -1
  -- Segment fraction at which the next boundary on each axis is crossed, and
  -- the fraction between two boundaries.
  local next_x = dx ~= 0 and ((dx > 0 and ix + 1 or ix) - px) / dx or huge
  local next_y = dy ~= 0 and ((dy > 0 and iy + 1 or iy) - py) / dy or huge
  local next_z = dz ~= 0 and ((dz > 0 and iz + 1 or iz) - pz) / dz or huge
  local delta_x = dx ~= 0 and step_x / dx or huge
  local delta_y = dy ~= 0 and step_y / dy or huge
  local delta_z = dz ~= 0 and step_z / dz or huge

  local fraction = enter
  while true do
    if cell(t, ix, iy, iz) then
      if axis == 0 then
        return 0, 0, 0, 0
      end
      -- Map normal (against the direction of travel on `axis`) to world axes.
      if axis == 1 then
        return fraction, -side, 0, 0
      elseif axis == 2 then
        return fraction, 0, 0, -side
      end
      return fraction, 0, side, 0
    end
    if next_x <= next_y and next_x <= next_z then
      fraction, axis, side = next_x, 1, step_x
      ix = ix + step_x
      next_x = next_x + delta_x
    elseif next_y <= next_z then
      fraction, axis, side = next_y, 2, step_y
      iy = iy + step_y
      next_y = next_y + delta_y
    else
      fraction, axis, side = next_z, 3, step_z
      iz = iz + step_z
      next_z = next_z + delta_z
    end
    if fraction > leave or ix < 0 or iy < 0 or iz < 0 or ix >= size_x or iy >= size_y or iz >= size_z then
      return nil
    end
  end
end

return terrain

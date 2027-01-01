-- World state: entities, their kinds, ground and terrain contact, and spatial
-- queries.
--
-- Entities live in an array kept sorted by id, so every iteration over the
-- world happens in the same order on every machine.

local body = require 'src.sim.body'
local config = require 'src.util.config'
local quat = require 'src.util.quat'
local terrain = require 'src.sim.terrain'

local world = {}

-- Dynamics models by name. A kind's data file picks one with `dynamics = '...'`;
-- 'static' entities only move when something places them.
local DYNAMICS = {
  quad = require 'src.sim.flight',
}

local STATIC = 'static'

local KIND_SCHEMA = {
  dynamics = 'string',
  collision_radius = 'number',
  crash_speed = 'number?',
}

local SETTINGS_SCHEMA = {
  gravity = 'number',
  air_density = 'number',
  ground_height = 'number',
  ground_friction = 'number',
}

-- terrain: optional voxel terrain (src/sim/terrain.lua) entities collide with,
-- on top of the flat ground every world has.
function world.new(settings, voxel_terrain)
  config.validate('world settings', settings, SETTINGS_SCHEMA)
  return {
    terrain = voxel_terrain,
    -- Working storage of the terrain contact query, reused every step.
    contact = {},
    tick = 0,
    gravity = settings.gravity,
    air_density = settings.air_density,
    ground_height = settings.ground_height,
    ground_friction = settings.ground_friction,
    entities = {},
    by_id = {},
    next_id = 1,
    kinds = {},
    events = {},
    event_count = 0,
  }
end

---------------------------------------------------------------------------------
-- Kinds
---------------------------------------------------------------------------------

-- Resolves a kind name to its loaded definition (data/kinds/<name>.lua), cached
-- per world. Names arrive over the network, so they are restricted to a safe
-- character set before being used as a module path.
function world.kind(w, name)
  local kind = w.kinds[name]
  if kind then
    return kind
  end
  if type(name) ~= 'string' or not name:match('^[%w_]+$') then
    error(("world: invalid kind name '%s'"):format(tostring(name)), 2)
  end

  local source = 'data.kinds.' .. name
  local def = config.load(source, KIND_SCHEMA)
  kind = {
    name = name,
    def = def,
    radius = def.collision_radius,
    crash_speed = def.crash_speed,
  }
  if def.dynamics ~= STATIC then
    local model = DYNAMICS[def.dynamics]
    if not model then
      error(("config %s: unknown dynamics '%s'"):format(source, def.dynamics), 0)
    end
    kind.model = model
    kind.params = model.prepare(source, def)
  end
  w.kinds[name] = kind
  return kind
end

---------------------------------------------------------------------------------
-- Entities
---------------------------------------------------------------------------------

local function insert_sorted(w, entity)
  local entities = w.entities
  local index = #entities + 1
  while index > 1 and entities[index - 1].id > entity.id do
    entities[index] = entities[index - 1]
    index = index - 1
  end
  entities[index] = entity
  w.by_id[entity.id] = entity
end

-- Creates an entity with a caller-chosen id. Used when mirroring a remote world;
-- local gameplay code calls spawn() instead.
function world.insert(w, id, kind_name, owner)
  if w.by_id[id] then
    error(('world: entity %d already exists'):format(id), 2)
  end
  local kind = world.kind(w, kind_name)
  local entity = {
    id = id,
    kind = kind_name,
    owner = owner,
    payload = 0,
    body = body.new(),
    input = { throttle = 0, roll = 0, pitch = 0, yaw = 0 },
    model = kind.model,
    params = kind.params,
    radius = kind.radius,
    crash_speed = kind.crash_speed,
    last_x = 0, last_y = 0, last_z = 0,
  }
  insert_sorted(w, entity)
  if id >= w.next_id then
    w.next_id = id + 1
  end
  return entity
end

-- Teleports an entity: sets pose, clears all motion.
function world.place(entity, x, y, z, yaw)
  local b = entity.body
  b.px, b.py, b.pz = x, y, z
  b.vx, b.vy, b.vz = 0, 0, 0
  b.qx, b.qy, b.qz, b.qw = quat.from_yaw(yaw)
  b.wx, b.wy, b.wz = 0, 0, 0
  b.thrust = 0
  entity.last_x, entity.last_y, entity.last_z = x, y, z
end

-- owner: player id controlling the entity, or 0 for none.
function world.spawn(w, kind_name, x, y, z, yaw, owner)
  local entity = world.insert(w, w.next_id, kind_name, owner)
  world.place(entity, x, y, z, yaw)
  return entity
end

function world.despawn(w, id)
  local entity = w.by_id[id]
  if not entity then
    error(('world: cannot despawn unknown entity %s'):format(tostring(id)), 2)
  end
  w.by_id[id] = nil
  local entities = w.entities
  for index = 1, #entities do
    if entities[index] == entity then
      table.remove(entities, index)
      return
    end
  end
end

function world.get(w, id)
  return w.by_id[id]
end

-- The vehicle a player flies: their lowest-id entity that has dynamics.
function world.vehicle_of(w, player_id)
  local entities = w.entities
  for index = 1, #entities do
    local entity = entities[index]
    if entity.owner == player_id and entity.model then
      return entity
    end
  end
  return nil
end

function world.set_input(entity, throttle, roll, pitch, yaw)
  local input = entity.input
  input.throttle, input.roll, input.pitch, input.yaw = throttle, roll, pitch, yaw
end

---------------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------------

function world.emit(w, event)
  w.event_count = w.event_count + 1
  w.events[w.event_count] = event
end

function world.clear_events(w)
  for index = 1, w.event_count do
    w.events[index] = nil
  end
  w.event_count = 0
end

---------------------------------------------------------------------------------
-- Stepping
---------------------------------------------------------------------------------

-- Keeps the entity above the ground. Returns the downward speed at contact, or
-- 0 when there was none.
local function resolve_ground(w, entity, dt)
  local b = entity.body
  local rest_height = w.ground_height + entity.radius
  if b.py >= rest_height then
    return 0
  end
  local impact = b.vy < 0 and -b.vy or 0
  b.py = rest_height
  if b.vy < 0 then
    b.vy = 0
  end
  local grip = 1 - w.ground_friction * dt
  if grip < 0 then
    grip = 0
  end
  b.vx, b.vz = b.vx * grip, b.vz * grip
  return impact
end

-- Keeps the entity out of the voxel terrain along the path it took this step:
-- it stops at the surface, loses the velocity pointing into it and is slowed
-- along it by the ground friction. Returns the speed into the surface at
-- contact, or 0 when there was none.
local function resolve_terrain(w, entity, dt)
  local b = entity.body
  local contact = w.contact
  terrain.move_sphere(w.terrain, contact, entity.last_x, entity.last_y, entity.last_z,
    b.px, b.py, b.pz, entity.radius, b.vx, b.vy, b.vz)
  if not contact.hit then
    return 0
  end
  local grip = 1 - w.ground_friction * dt
  if grip < 0 then
    grip = 0
  end
  b.px, b.py, b.pz = contact.x, contact.y, contact.z
  b.vx, b.vy, b.vz = contact.vx * grip, contact.vy * grip, contact.vz * grip
  return contact.speed
end

-- Advances a single entity. Returns the speed of its hardest impact on the
-- ground or the terrain (0 if none). Used directly by client prediction, which
-- must not produce authoritative events.
function world.step_entity(w, entity, dt)
  if not entity.model then
    return 0
  end
  local b = entity.body
  entity.last_x, entity.last_y, entity.last_z = b.px, b.py, b.pz
  entity.model.step(b, entity.params, entity.input, dt, entity.payload, w.gravity, w.air_density)
  if not w.terrain then
    return resolve_ground(w, entity, dt)
  end
  local terrain_impact = resolve_terrain(w, entity, dt)
  local ground_impact = resolve_ground(w, entity, dt)
  return terrain_impact > ground_impact and terrain_impact or ground_impact
end

function world.step(w, dt)
  local entities = w.entities
  for index = 1, #entities do
    local entity = entities[index]
    local impact = world.step_entity(w, entity, dt)
    if entity.crash_speed and impact > entity.crash_speed then
      world.emit(w, { type = 'crash', entity = entity.id, speed = impact })
    end
  end
  w.tick = w.tick + 1
end

---------------------------------------------------------------------------------
-- Queries
---------------------------------------------------------------------------------

-- Fills `out` with entities whose centre lies within `radius` of the point, in
-- id order. Returns how many were written; `out` is reused by the caller.
function world.query_sphere(w, x, y, z, radius, out)
  local count = 0
  local radius_squared = radius * radius
  local entities = w.entities
  for index = 1, #entities do
    local entity = entities[index]
    local b = entity.body
    local dx, dy, dz = b.px - x, b.py - y, b.pz - z
    if dx * dx + dy * dy + dz * dz <= radius_squared then
      count = count + 1
      out[count] = entity
    end
  end
  for index = count + 1, #out do
    out[index] = nil
  end
  return count
end

-- Height (y) of the surface under the point: the top of the terrain there, or
-- the flat ground where there is no terrain or it lies lower.
function world.ground_height(w, x, z)
  local height = w.terrain and terrain.height(w.terrain, x, z)
  if height and height > w.ground_height then
    return height
  end
  return w.ground_height
end

-- Did the entity's movement during the last step pass through a disc (a gate
-- opening) centred at c with unit normal n? Returns 1 when it crossed in the
-- direction of the normal, -1 against it, 0 for no crossing.
function world.crossed_disc(entity, cx, cy, cz, nx, ny, nz, radius)
  local b = entity.body
  local before = (entity.last_x - cx) * nx + (entity.last_y - cy) * ny + (entity.last_z - cz) * nz
  local after = (b.px - cx) * nx + (b.py - cy) * ny + (b.pz - cz) * nz
  if (before < 0) == (after < 0) then
    return 0
  end
  local t = before / (before - after)
  local hx = entity.last_x + (b.px - entity.last_x) * t - cx
  local hy = entity.last_y + (b.py - entity.last_y) * t - cy
  local hz = entity.last_z + (b.pz - entity.last_z) * t - cz
  if hx * hx + hy * hy + hz * hz > radius * radius then
    return 0
  end
  return before < 0 and 1 or -1
end

return world

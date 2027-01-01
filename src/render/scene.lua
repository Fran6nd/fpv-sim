-- Draws the simulation world: ground and entities. Reads simulation state and
-- never changes it.

local config = require 'src.util.config'
local quat = require 'src.util.quat'
local world = require 'src.sim.world'

local scene = {}

local GROUND_SIZE = 600
local GRID_CELLS = 120
local GRID_LIFT = 0.02
local GROUND_COLOR = { 0.2, 0.42, 0.22 }
local GRID_COLOR = { 0.28, 0.55, 0.3 }

local PLAYER_COLORS = {
  { 0.95, 0.3, 0.25 },
  { 0.25, 0.55, 0.95 },
  { 0.95, 0.8, 0.2 },
  { 0.7, 0.35, 0.9 },
}
local NEUTRAL_COLOR = { 0.75, 0.6, 0.4 }
local FRAME_COLOR = { 0.12, 0.12, 0.14 }

local FLAT = math.pi / 2

local function owner_color(owner)
  if owner == 0 then
    return NEUTRAL_COLOR
  end
  return PLAYER_COLORS[(owner - 1) % #PLAYER_COLORS + 1]
end

-- Entity shapes, drawn in the entity's own frame. Chosen by the kind's `visual`.
local SHAPES = {}

function SHAPES.quad(pass, entity, def)
  local color = owner_color(entity.owner)
  local reach, rotor = def.arm_reach, def.rotor_radius
  local span = reach * 2 * math.sqrt(2)
  pass:setColor(FRAME_COLOR[1], FRAME_COLOR[2], FRAME_COLOR[3])
  pass:box(0, 0, 0, span, reach * 0.12, reach * 0.3, math.pi / 4, 0, 1, 0)
  pass:box(0, 0, 0, span, reach * 0.12, reach * 0.3, -math.pi / 4, 0, 1, 0)
  pass:setColor(color[1], color[2], color[3])
  pass:box(0, reach * 0.2, 0, reach * 0.6, reach * 0.4, reach * 1.7)
  for side = -1, 1, 2 do
    for fore = -1, 1, 2 do
      pass:cylinder(side * reach, reach * 0.25, fore * reach, rotor, rotor * 0.1, FLAT, 1, 0, 0)
    end
  end
end

function SHAPES.crate(pass, entity)
  local size = entity.radius * 1.6
  pass:setColor(NEUTRAL_COLOR[1], NEUTRAL_COLOR[2], NEUTRAL_COLOR[3])
  pass:box(0, 0, 0, size, size, size)
end

local QUAD_SCHEMA = { arm_reach = 'number', rotor_radius = 'number' }
local VISUAL_SCHEMAS = { quad = QUAD_SCHEMA, crate = {} }

-- Looks up how to draw a kind, checking once that its data has what the shape needs.
local function shape_for(checked, w, entity)
  local def = world.kind(w, entity.kind).def
  local shape = SHAPES[def.visual]
  if not shape then
    error(("scene: kind '%s' has unknown visual '%s'"):format(entity.kind, tostring(def.visual)), 0)
  end
  if not checked[entity.kind] then
    config.validate('data.kinds.' .. entity.kind, def, VISUAL_SCHEMAS[def.visual])
    checked[entity.kind] = true
  end
  return shape, def
end

local function draw_ground(pass, height)
  pass:setColor(GROUND_COLOR[1], GROUND_COLOR[2], GROUND_COLOR[3])
  pass:plane(0, height, 0, GROUND_SIZE, GROUND_SIZE, -FLAT, 1, 0, 0)
  pass:setColor(GRID_COLOR[1], GRID_COLOR[2], GRID_COLOR[3])
  pass:plane(0, height + GRID_LIFT, 0, GROUND_SIZE, GROUND_SIZE, -FLAT, 1, 0, 0, 'line', GRID_CELLS, GRID_CELLS)
end

local checked_kinds = {}

-- game: the running game (net/client.lua or net/offline.lua surface).
-- hidden: an entity to leave out, normally the vehicle the camera rides on.
function scene.draw(pass, game, hidden)
  local w = game.world
  draw_ground(pass, w.ground_height)
  local entities = w.entities
  for index = 1, #entities do
    local entity = entities[index]
    if entity ~= hidden then
      local x, y, z, qx, qy, qz, qw = game:pose(entity)
      pass:push()
      pass:translate(x, y, z)
      pass:rotate(quat.to_angle_axis(qx, qy, qz, qw))
      local shape, def = shape_for(checked_kinds, w, entity)
      shape(pass, entity, def)
      pass:pop()
    end
  end
  pass:setColor(1, 1, 1)
end

return scene

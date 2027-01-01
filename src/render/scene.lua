-- Draws the simulation world: ground and entities. Reads simulation state and
-- never changes it.
--
-- Entities are drawn from the glTF model their kind names in `model`. The
-- models come from scripts/build-models.py: metres, +Y up, nose toward -Z,
-- origin at the entity's centre. The material named `accent` is white in the
-- file and is multiplied by the owning player's colour here. A node named
-- `camera` is a tilting camera: it is drawn turned up about its own X axis by
-- the kind's `camera.tilt` (degrees) when the kind gives one, and as the file
-- poses it otherwise.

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
local UNTINTED = { 1, 1, 1 }

local FLAT = math.pi / 2

local ACCENT_MATERIAL = 'accent'
local CAMERA_NODE = 'camera'
local MODEL_SCHEMA = { model = 'string' }
local CAMERA_TILT_SCHEMA = { camera = { tilt = 'number?' } }

-- Shades models by their normals: light from the sky above, a little bounced
-- back from the ground, and a sun. The engine's default shader is unlit, which
-- would flatten a single-colour part into a silhouette.
local MODEL_FRAGMENT = [[
  const vec3 SUN_DIRECTION = vec3(0.39, 0.79, 0.47);
  const vec3 SUN_LIGHT = vec3(0.62, 0.59, 0.53);
  const vec3 SKY_LIGHT = vec3(0.42, 0.46, 0.54);
  const vec3 GROUND_LIGHT = vec3(0.2, 0.2, 0.18);

  vec4 lovrmain() {
    vec3 normal = normalize(Normal);
    vec3 light = mix(GROUND_LIGHT, SKY_LIGHT, 0.5 + 0.5 * normal.y);
    light += SUN_LIGHT * max(dot(normal, SUN_DIRECTION), 0.);
    return vec4(Color.rgb * light, Color.a);
  }
]]

local function owner_color(owner)
  if owner == 0 then
    return NEUTRAL_COLOR
  end
  return PLAYER_COLORS[(owner - 1) % #PLAYER_COLORS + 1]
end

-- Lists a model's drawable parts, one per node and material, each with the
-- pose of its node within the model. They are split into the opaque ones and
-- the see-through ones, which are drawn last so they blend over the rest.
-- camera_tilt: radians to turn the camera node up by, or nil to keep its pose.
local function parts_of(model, camera_tilt)
  local solid, clear = {}, {}
  for node = 1, model:getNodeCount() do
    local mesh = model:getNodeMesh(node)
    local x, y, z, angle, ax, ay, az = model:getNodePose(node)
    if camera_tilt and model:getNodeName(node) == CAMERA_NODE then
      angle, ax, ay, az = camera_tilt, 1, 0, 0
    end
    for part = 1, mesh and model:getMeshPartCount(mesh) or 0 do
      local material = model:getMeshMaterial(mesh, part)
      local entry = {
        mesh = mesh, part = part, accent = false,
        x = x, y = y, z = z, angle = angle, ax = ax, ay = ay, az = az,
      }
      local list = solid
      if material then
        entry.accent = model:getMaterialName(material) == ACCENT_MATERIAL
        if model:getMaterial(material):getProperties().color[4] < 1 then
          list = clear
        end
      end
      list[#list + 1] = entry
    end
  end
  return solid, clear
end

local function load_visual(kind_name, def)
  local source = 'data.kinds.' .. kind_name
  config.validate(source, def, MODEL_SCHEMA)
  if not lovr.filesystem.isFile(def.model) then
    error(("scene: kind '%s': model file '%s' not found"):format(kind_name, def.model), 0)
  end
  local camera_tilt
  if def.camera ~= nil then
    config.validate(source, def, CAMERA_TILT_SCHEMA)
    camera_tilt = def.camera.tilt and math.rad(def.camera.tilt)
  end
  local model = lovr.graphics.newModel(def.model)
  local solid, clear = parts_of(model, camera_tilt)
  return { model = model, solid = solid, clear = clear }
end

-- Models by kind name: each file is loaded the first time its kind is drawn
-- and kept for the life of the program.
local visuals = {}

local function visual_for(w, kind_name)
  local visual = visuals[kind_name]
  if not visual then
    visual = load_visual(kind_name, world.kind(w, kind_name).def)
    visuals[kind_name] = visual
  end
  return visual
end

local function draw_parts(pass, model, parts, tint)
  for index = 1, #parts do
    local entry = parts[index]
    local color = entry.accent and tint or UNTINTED
    pass:setColor(color[1], color[2], color[3])
    pass:drawPart(model, entry.mesh, entry.part,
      entry.x, entry.y, entry.z, 1, entry.angle, entry.ax, entry.ay, entry.az)
  end
end

-- Draws one layer (`solid` or `clear`) of every entity's model at its pose.
local function draw_entities(pass, game, hidden, layer)
  local w = game.world
  local entities = w.entities
  for index = 1, #entities do
    local entity = entities[index]
    if entity ~= hidden then
      local visual = visual_for(w, entity.kind)
      local parts = visual[layer]
      if #parts > 0 then
        local x, y, z, qx, qy, qz, qw = game:pose(entity)
        pass:push()
        pass:translate(x, y, z)
        pass:rotate(quat.to_angle_axis(qx, qy, qz, qw))
        draw_parts(pass, visual.model, parts, owner_color(entity.owner))
        pass:pop()
      end
    end
  end
end

local function draw_ground(pass, height)
  pass:setColor(GROUND_COLOR[1], GROUND_COLOR[2], GROUND_COLOR[3])
  pass:plane(0, height, 0, GROUND_SIZE, GROUND_SIZE, -FLAT, 1, 0, 0)
  pass:setColor(GRID_COLOR[1], GRID_COLOR[2], GRID_COLOR[3])
  pass:plane(0, height + GRID_LIFT, 0, GROUND_SIZE, GROUND_SIZE, -FLAT, 1, 0, 0, 'line', GRID_CELLS, GRID_CELLS)
end

local model_shader

-- game: the running game (net/client.lua or net/offline.lua surface).
-- hidden: an entity to leave out, normally the vehicle the camera rides on.
function scene.draw(pass, game, hidden)
  draw_ground(pass, game.world.ground_height)
  model_shader = model_shader or lovr.graphics.newShader('unlit', MODEL_FRAGMENT)
  pass:setShader(model_shader)
  draw_entities(pass, game, hidden, 'solid')
  pass:setDepthWrite(false)
  draw_entities(pass, game, hidden, 'clear')
  pass:setDepthWrite(true)
  pass:setShader()
  pass:setColor(1, 1, 1)
end

return scene

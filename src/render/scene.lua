-- Draws the simulation world: ground, voxel terrain and entities. Reads
-- simulation state and never changes it.
--
-- Terrain (the world's voxel map, when it has one) is drawn from meshes built
-- by util/voxel_mesh.lua, one per square chunk of columns. Their positions are
-- metres from the map's corner in world axes, so every chunk is drawn at the
-- terrain's origin and the picture coincides with what the simulation collides
-- with. Meshing a whole map takes most of a second, so the chunks are built a
-- few milliseconds per frame, nearest the pilot first, and the terrain fills
-- in over the first seconds of a flight. This module owns the meshes: they
-- are released when another terrain is drawn or scene.release_terrain() is
-- called.
--
-- Entities are drawn from the glTF model their kind names in `model`. The
-- models come from scripts/build-models.py: metres, +Y up, nose toward -Z,
-- origin at the entity's centre. The material named `accent` is white in the
-- file and is multiplied by the owning player's colour here. A node named
-- `camera` is a tilting camera: it is drawn turned up about its own X axis by
-- the kind's `camera.tilt` (degrees) when the kind gives one, and as the file
-- poses it otherwise.

local chunk_queue = require 'src.util.chunk_queue'
local config = require 'src.util.config'
local quat = require 'src.util.quat'
local voxel_mesh = require 'src.util.voxel_mesh'
local world = require 'src.sim.world'

local scene = {}

local GROUND_SIZE = 600
local GRID_CELLS = 120
local GRID_LIFT = 0.02
local GROUND_COLOR = { 0.2, 0.42, 0.22 }
local GRID_COLOR = { 0.28, 0.55, 0.3 }

-- Depth offset of the flat ground (constant, slope-scaled; negative is away
-- from the camera): where terrain lies level with the ground, the terrain
-- shows. The grid lines sit GRID_LIFT higher and stay visible on such terrain.
local GROUND_DEPTH_OFFSET = { -16, -2 }

-- Columns along the side of one terrain chunk.
local TERRAIN_CHUNK = 32
-- Seconds a frame spends meshing terrain while chunks remain.
local TERRAIN_BUDGET = 0.004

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

-- Shades models and terrain by their normals: light from the sky above, a
-- little bounced back from the ground, and a sun. The engine's default shader
-- is unlit, which would flatten a single-colour part into a silhouette. Color
-- already carries the vertex colour, which is where terrain gets its own.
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
  pass:setDepthOffset(GROUND_DEPTH_OFFSET[1], GROUND_DEPTH_OFFSET[2])
  pass:setColor(GROUND_COLOR[1], GROUND_COLOR[2], GROUND_COLOR[3])
  pass:plane(0, height, 0, GROUND_SIZE, GROUND_SIZE, -FLAT, 1, 0, 0)
  pass:setColor(GRID_COLOR[1], GRID_COLOR[2], GRID_COLOR[3])
  pass:plane(0, height + GRID_LIFT, 0, GROUND_SIZE, GROUND_SIZE, -FLAT, 1, 0, 0, 'line', GRID_CELLS, GRID_CELLS)
  pass:setDepthOffset()
end

---------------------------------------------------------------------------------
-- Terrain
---------------------------------------------------------------------------------

-- The terrain being drawn: { terrain, queue, meshes, count }, or nil.
local terrain_visual

-- Releases the terrain meshes. Call when a flight ends; drawing a world with
-- another terrain, or none, does the same.
function scene.release_terrain()
  if not terrain_visual then
    return
  end
  for index = 1, terrain_visual.count do
    terrain_visual.meshes[index]:release()
  end
  terrain_visual = nil
end

-- Share of the terrain meshed so far, 0..1, or nil when there is no terrain
-- or all of it is showing.
function scene.terrain_progress()
  if not terrain_visual or chunk_queue.finished(terrain_visual.queue) then
    return nil
  end
  return chunk_queue.progress(terrain_visual.queue)
end

-- The map column under the local pilot's vehicle, or under the world origin
-- while they have none: where meshing starts.
local function focus_column(game, voxel_terrain)
  local vehicle = game.player and world.vehicle_of(game.world, game.player)
  local x, z = 0, 0
  if vehicle then
    x, z = vehicle.body.px, vehicle.body.pz
  end
  return (x - voxel_terrain.origin_x) / voxel_terrain.voxel_size,
         (z - voxel_terrain.origin_z) / voxel_terrain.voxel_size
end

local function start_terrain(game, voxel_terrain)
  local focus_x, focus_y = focus_column(game, voxel_terrain)
  terrain_visual = {
    terrain = voxel_terrain,
    queue = chunk_queue.new(voxel_terrain.size_x, voxel_terrain.size_y, TERRAIN_CHUNK, focus_x, focus_y),
    meshes = {},
    count = 0,
  }
end

-- Meshes one chunk of columns and keeps its mesh; a chunk of nothing but air
-- leaves none. The blobs only carry the data into the mesh.
local function build_chunk(x0, y0, x1, y1)
  local visual = terrain_visual
  local built = voxel_mesh.from_map(visual.terrain.map, visual.terrain.voxel_size, x0, y0, x1, y1)
  if built.quad_count == 0 then
    return
  end
  local vertices = lovr.data.newBlob(voxel_mesh.vertex_data(built), 'terrain vertices')
  local indices = lovr.data.newBlob(voxel_mesh.index_data(built), 'terrain indices')
  local mesh = lovr.graphics.newMesh(voxel_mesh.FORMAT, vertices, 'gpu')
  mesh:setIndices(indices, 'u32')
  vertices:release()
  indices:release()
  visual.count = visual.count + 1
  visual.meshes[visual.count] = mesh
end

-- Makes `terrain_visual` the visual of the world's terrain (nil for a world
-- without one) and spends this frame's meshing budget on it.
local function update_terrain(game)
  local voxel_terrain = game.world.terrain
  if terrain_visual and terrain_visual.terrain ~= voxel_terrain then
    scene.release_terrain()
  end
  if not voxel_terrain then
    return
  end
  if not terrain_visual then
    start_terrain(game, voxel_terrain)
  end
  if not chunk_queue.finished(terrain_visual.queue) then
    chunk_queue.work(terrain_visual.queue, TERRAIN_BUDGET, lovr.timer.getTime, build_chunk)
  end
end

local function draw_terrain(pass)
  local voxel_terrain = terrain_visual.terrain
  pass:push()
  pass:translate(voxel_terrain.origin_x, voxel_terrain.origin_y, voxel_terrain.origin_z)
  pass:setColor(1, 1, 1)
  pass:setCullMode('back')
  for index = 1, terrain_visual.count do
    pass:draw(terrain_visual.meshes[index])
  end
  pass:setCullMode()
  pass:pop()
end

local model_shader

-- game: the running game (net/client.lua or net/offline.lua surface).
-- hidden: an entity to leave out, normally the vehicle the camera rides on.
function scene.draw(pass, game, hidden)
  update_terrain(game)
  draw_ground(pass, game.world.ground_height)
  model_shader = model_shader or lovr.graphics.newShader('unlit', MODEL_FRAGMENT)
  pass:setShader(model_shader)
  if terrain_visual then
    draw_terrain(pass)
  end
  draw_entities(pass, game, hidden, 'solid')
  pass:setDepthWrite(false)
  draw_entities(pass, game, hidden, 'clear')
  pass:setDepthWrite(true)
  pass:setShader()
  pass:setColor(1, 1, 1)
end

return scene

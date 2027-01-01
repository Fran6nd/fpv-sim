-- Kamikaze: fly a single-use drone into (or near) each target and detonate. The
-- payload clears every target inside its blast radius, closer ones scoring more.
-- Each detonation spends the drone and a fresh one launches until the pilot runs
-- out. The round is won when every target is gone and lost when the drones are.
--
-- A detonation happens when the drone reaches a target (within contact_radius) or
-- when it hits the ground or terrain hard enough to crash. It destroys every
-- target whose centre lies within blast_radius of the detonation point, found
-- with world.query_sphere, which returns entities in the same (id) order on every
-- machine, so server and client prediction agree.
--
-- Replicated state
--   phase               'waiting' | 'flying' | 'finished'
--   outcome             'cleared' (all targets down) | 'failed', set when finished
--   start_tick          tick the round clock started
--   end_tick            tick the round ended, 0 until then
--   targets_total       targets placed at the start of the round
--   targets_left        targets still standing
--   blast               last detonation { x, y, z, tick, radius }, for the effect
--   pilots[player_id]   { slot, vehicle, drones_left, score, destroyed }

local config = require 'src.util.config'
local grid = require 'src.sim.grid'
local world = require 'src.sim.world'

local POINT_SCHEMA = { x = 'number', z = 'number' }
local POSE_SCHEMA = { x = 'number', y = 'number', z = 'number', yaw = 'number' }

local SCHEMA = {
  vehicles = 'table',
  target_kind = 'string',
  payload = 'string',
  payload_mass = 'number',
  blast_radius = 'number',
  contact_radius = 'number',
  drones = 'number',
  base_points = 'number',
  time_limit = 'number',
  spawns = 'table',
  targets = 'table',
}

local RING_THICKNESS = 0.07
local RING_LIFT = 0.04
local FLAT = math.pi / 2
local TARGET_COLOR = { 0.95, 0.35, 0.2 }
-- Seconds the detonation flash stays on screen after it goes off.
local BLAST_SECONDS = 0.6
local BLAST_COLOR = { 1.0, 0.72, 0.2 }

local function validate(cfg)
  config.validate('data.modes.kamikaze', cfg, SCHEMA)
  if #cfg.vehicles < 1 then
    error('config data.modes.kamikaze: needs at least one vehicle', 0)
  end
  if #cfg.spawns < 1 then
    error('config data.modes.kamikaze: needs at least one spawn', 0)
  end
  if #cfg.targets < 1 then
    error('config data.modes.kamikaze: needs at least one target', 0)
  end
  for index, spawn in ipairs(cfg.spawns) do
    config.validate(('data.modes.kamikaze spawns[%d]'):format(index), spawn, POSE_SCHEMA)
  end
  for index, target in ipairs(cfg.targets) do
    config.validate(('data.modes.kamikaze targets[%d]'):format(index), target, POINT_SCHEMA)
  end
  if cfg.drones < 1 then
    error('config data.modes.kamikaze: drones must be >= 1', 0)
  end
  if cfg.blast_radius <= 0 or cfg.contact_radius <= 0 then
    error('config data.modes.kamikaze: blast_radius and contact_radius must be > 0', 0)
  end
end

-- Places the round's targets on the ground, each as a destructible entity.
local function place_targets(ctx)
  local cfg, state = ctx.config, ctx.state
  for index = 1, #cfg.targets do
    local spot = cfg.targets[index]
    local target = ctx.spawn(cfg.target_kind, spot.x, 0, spot.z, 0)
    ctx.place(target, spot.x, ctx.ground_height(spot.x, spot.z) + target.radius, spot.z, 0)
  end
  state.targets_total = #cfg.targets
  state.targets_left = #cfg.targets
end

local function launch(ctx, pilot, player_id)
  local spawn = ctx.config.spawns[pilot.slot]
  local drone = ctx.spawn(pilot.vehicle, spawn.x, spawn.y, spawn.z, math.rad(spawn.yaw), player_id)
  ctx.set_payload(drone, ctx.config.payload_mass)
end

-- Destroys every target within the blast radius of the point, scoring each by how
-- close it was, then spends the drone and launches the next one if the pilot has
-- one and the round is still on.
local function detonate(ctx, player_id, x, y, z)
  local cfg, state = ctx.config, ctx.state
  local pilot = state.pilots[player_id]
  local hits = ctx.scratch.blast_query
  local count = world.query_sphere(ctx.world, x, y, z, cfg.blast_radius, hits)
  for index = 1, count do
    local entity = hits[index]
    if entity.kind == cfg.target_kind then
      local b = entity.body
      local dx, dy, dz = b.px - x, b.py - y, b.pz - z
      local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
      local proximity = 1 - distance / cfg.blast_radius
      if proximity < 0 then
        proximity = 0
      end
      pilot.score = pilot.score + cfg.base_points + math.floor(cfg.base_points * proximity)
      pilot.destroyed = pilot.destroyed + 1
      state.targets_left = state.targets_left - 1
      ctx.despawn(entity.id)
    end
  end

  state.blast = { x = x, y = y, z = z, tick = ctx.world.tick, radius = cfg.blast_radius }

  local drone = ctx.vehicle(player_id)
  if drone then
    ctx.despawn(drone.id)
  end
  pilot.drones_left = pilot.drones_left - 1
  if state.targets_left > 0 and pilot.drones_left > 0 then
    launch(ctx, pilot, player_id)
  end
end

-- True when the drone has reached a target, i.e. a target's centre lies within
-- the contact radius of the drone's centre.
local function reached_target(ctx, body)
  local cfg = ctx.config
  local hits = ctx.scratch.contact_query
  local count = world.query_sphere(ctx.world, body.px, body.py, body.pz, cfg.contact_radius, hits)
  for index = 1, count do
    if hits[index].kind == cfg.target_kind then
      return true
    end
  end
  return false
end

local function join(ctx, player_id, vehicle)
  local state = ctx.state
  local slot = grid.free_slot(state.pilots, #ctx.config.spawns)
  local pilot = {
    slot = slot,
    vehicle = vehicle,
    drones_left = ctx.config.drones,
    score = 0,
    destroyed = 0,
  }
  state.pilots[player_id] = pilot
  if state.phase == 'waiting' then
    state.phase = 'flying'
    state.start_tick = ctx.world.tick
  end
  launch(ctx, pilot, player_id)
end

local function leave(ctx, player_id)
  local drone = ctx.vehicle(player_id)
  if drone then
    ctx.despawn(drone.id)
  end
  ctx.state.pilots[player_id] = nil
end

-- A round is lost once every pilot present has spent their last drone; an empty
-- session is not lost, it is simply waiting for the clock.
local function all_pilots_out(state, players)
  if #players == 0 then
    return false
  end
  for index = 1, #players do
    local pilot = state.pilots[players[index].id]
    if pilot and pilot.drones_left > 0 then
      return false
    end
  end
  return true
end

local function finish(ctx, outcome)
  local state = ctx.state
  state.phase = 'finished'
  state.outcome = outcome
  state.end_tick = ctx.world.tick
end

local function ahead(a, b)
  if a.score ~= b.score then
    return a.score > b.score
  end
  if a.destroyed ~= b.destroyed then
    return a.destroyed > b.destroyed
  end
  return a.player < b.player
end

local function standings(ctx)
  local rows = {}
  local players = ctx.players()
  for index = 1, #players do
    local pilot = ctx.state.pilots[players[index].id]
    if pilot then
      rows[#rows + 1] = {
        player = players[index].id,
        name = players[index].name,
        score = pilot.score,
        destroyed = pilot.destroyed,
      }
    end
  end
  table.sort(rows, ahead)
  return rows
end

---------------------------------------------------------------------------------
-- Mode contract
---------------------------------------------------------------------------------

local function load(ctx)
  validate(ctx.config)
  local state = ctx.state
  state.phase = 'waiting'
  state.outcome = nil
  state.start_tick = 0
  state.end_tick = 0
  state.targets_total = 0
  state.targets_left = 0
  state.blast = nil
  state.pilots = {}
  ctx.scratch.blast_query = {}
  ctx.scratch.contact_query = {}
end

local function step(ctx)
  local state = ctx.state
  if state.phase ~= 'flying' then
    return
  end

  local players = ctx.players()
  for index = 1, #players do
    local player_id = players[index].id
    local pilot = state.pilots[player_id]
    local drone = ctx.vehicle(player_id)
    if pilot and drone and state.targets_left > 0 and reached_target(ctx, drone.body) then
      local b = drone.body
      detonate(ctx, player_id, b.px, b.py, b.pz)
    end
  end

  if state.targets_left <= 0 then
    finish(ctx, 'cleared')
  elseif all_pilots_out(state, players) then
    finish(ctx, 'failed')
  elseif ctx.world.tick - state.start_tick >= math.floor(ctx.config.time_limit * ctx.tick_rate + 0.5) then
    finish(ctx, 'failed')
  end
end

local function on_event(ctx, event)
  local state = ctx.state
  if event.type == 'session_started' then
    place_targets(ctx)
  elseif event.type == 'player_joined' then
    join(ctx, event.player, event.vehicle)
  elseif event.type == 'player_left' then
    leave(ctx, event.player)
  elseif event.type == 'crash' then
    local entity = ctx.entity(event.entity)
    if state.phase == 'flying' and state.targets_left > 0 and entity
        and state.pilots[entity.owner] and entity == ctx.vehicle(entity.owner) then
      local b = entity.body
      detonate(ctx, entity.owner, b.px, b.py, b.pz)
    end
  end
end

local function draw_targets(ctx, pass)
  local cfg = ctx.config
  local entities = ctx.world.entities
  pass:setColor(TARGET_COLOR[1], TARGET_COLOR[2], TARGET_COLOR[3])
  for index = 1, #entities do
    local entity = entities[index]
    if entity.kind == cfg.target_kind then
      local b = entity.body
      local base = ctx.ground_height(b.px, b.pz) + RING_LIFT
      pass:torus(b.px, base, b.pz, entity.radius + RING_THICKNESS, RING_THICKNESS, FLAT, 1, 0, 0)
    end
  end
end

local function draw_blast(ctx, pass)
  local blast = ctx.state.blast
  if not blast then
    return
  end
  local age = ctx.world.tick - blast.tick
  local life = math.floor(ctx.tick_rate * BLAST_SECONDS + 0.5)
  if age < 0 or age >= life then
    return
  end
  local t = age / life
  pass:setColor(BLAST_COLOR[1], BLAST_COLOR[2], BLAST_COLOR[3], 1 - t)
  pass:sphere(blast.x, blast.y, blast.z, blast.radius * (0.25 + 0.75 * t))
  pass:setColor(1, 1, 1, 1)
end

local function draw(ctx, pass)
  local state, cfg, hud = ctx.state, ctx.config, ctx.hud
  draw_targets(ctx, pass)
  draw_blast(ctx, pass)

  if state.phase == 'waiting' then
    hud:line('Waiting for pilots')
  elseif state.phase == 'finished' then
    hud:line(state.outcome == 'cleared' and 'All targets destroyed' or 'Out of drones')
  elseif state.phase == 'flying' then
    local remaining = cfg.time_limit - (ctx.world.tick - state.start_tick) * ctx.dt
    hud:line(('Time left %.0f s'):format(math.max(0, remaining)))
  end
  hud:line(('Targets left %d/%d'):format(state.targets_left or 0, state.targets_total or 0))

  local pilot = state.pilots and ctx.local_player and state.pilots[ctx.local_player]
  if pilot then
    hud:line(('Drones left %d'):format(pilot.drones_left))
    hud:line(('Score %d'):format(pilot.score))
    hud:line(('Payload %s'):format(cfg.payload))
  end
end

local function finished(ctx)
  local state = ctx.state
  if state.phase ~= 'finished' then
    return false
  end
  return true, {
    outcome = state.outcome,
    destroyed = state.targets_total - state.targets_left,
    targets = state.targets_total,
    time = (state.end_tick - state.start_tick) * ctx.dt,
    standings = standings(ctx),
  }
end

return {
  id = 'kamikaze',
  load = load,
  step = step,
  on_event = on_event,
  draw = draw,
  finished = finished,
}

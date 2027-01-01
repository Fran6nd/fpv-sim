-- Delivery: grab the parcel at its pad and set it down in the drop zone. One
-- order is live at a time and every pilot competes for it. First to the target
-- number of deliveries wins; otherwise the best score when time runs out.
--
-- Replicated state
--   phase               'waiting' | 'flying' | 'finished'
--   start_tick          tick the round clock started
--   end_tick            tick the round ended, 0 until then
--   order               { number, parcel, pad, drop, carrier }
--                       parcel = entity id, pad/drop = indices into the config,
--                       carrier = player id or 0
--   pilots[player_id]   { slot, score }

local config = require 'src.util.config'
local grid = require 'src.sim.grid'

local POINT_SCHEMA = { x = 'number', z = 'number' }
local POSE_SCHEMA = { x = 'number', y = 'number', z = 'number', yaw = 'number' }

local SCHEMA = {
  vehicles = 'table',
  parcel = 'string',
  parcel_mass = 'number',
  carry_offset = 'number',
  pickup_radius = 'number',
  handling_speed = 'number',
  drop_radius = 'number',
  drop_height = 'number',
  target = 'number',
  time_limit = 'number',
  spawns = 'table',
  pads = 'table',
  drops = 'table',
}

local MARKER_HEIGHT = 0.05
local PAD_COLOR = { 0.2, 0.6, 1.0 }
local DROP_COLOR = { 0.2, 1.0, 0.35 }

local function validate(cfg)
  config.validate('data.modes.delivery', cfg, SCHEMA)
  local lists = { spawns = POSE_SCHEMA, pads = POINT_SCHEMA, drops = POINT_SCHEMA }
  for name, schema in pairs(lists) do
    if #cfg[name] < 1 then
      error(('config data.modes.delivery: needs at least one entry in %s'):format(name), 0)
    end
    for index, entry in ipairs(cfg[name]) do
      config.validate(('data.modes.delivery %s[%d]'):format(name, index), entry, schema)
    end
  end
  if cfg.target < 1 then
    error('config data.modes.delivery: target must be >= 1', 0)
  end
end

local function speed_of(entity)
  local b = entity.body
  return math.sqrt(b.vx * b.vx + b.vy * b.vy + b.vz * b.vz)
end

local function ground_rest_height(ctx, entity)
  return ctx.world.ground_height + entity.radius
end

local function place_on_grid(ctx, vehicle, slot)
  local spawn = ctx.config.spawns[slot]
  ctx.place(vehicle, spawn.x, spawn.y, spawn.z, math.rad(spawn.yaw))
end

-- Creates order `number`: a fresh parcel on the next pad, bound for the next drop.
local function open_order(ctx, number)
  local cfg = ctx.config
  local pad_index = (number - 1) % #cfg.pads + 1
  local drop_index = (number - 1) % #cfg.drops + 1
  local pad = cfg.pads[pad_index]
  local parcel = ctx.spawn(cfg.parcel, pad.x, 0, pad.z, 0)
  ctx.place(parcel, pad.x, ground_rest_height(ctx, parcel), pad.z, 0)
  ctx.state.order = {
    number = number,
    parcel = parcel.id,
    pad = pad_index,
    drop = drop_index,
    carrier = 0,
  }
end

-- Releases the parcel onto the ground below its carrier.
local function release_parcel(ctx)
  local order = ctx.state.order
  local carrier = ctx.vehicle(order.carrier)
  local parcel = ctx.entity(order.parcel)
  local above = carrier and carrier.body or parcel.body
  ctx.place(parcel, above.px, ground_rest_height(ctx, parcel), above.pz, 0)
  if carrier then
    ctx.set_payload(carrier, 0)
  end
  order.carrier = 0
end

local function try_pickup(ctx, players)
  local cfg, order = ctx.config, ctx.state.order
  local parcel = ctx.entity(order.parcel).body
  local reach_squared = cfg.pickup_radius * cfg.pickup_radius
  for index = 1, #players do
    local vehicle = ctx.vehicle(players[index].id)
    if vehicle and speed_of(vehicle) <= cfg.handling_speed then
      local b = vehicle.body
      local dx, dy, dz = b.px - parcel.px, b.py - parcel.py, b.pz - parcel.pz
      if dx * dx + dy * dy + dz * dz <= reach_squared then
        order.carrier = players[index].id
        ctx.set_payload(vehicle, cfg.parcel_mass)
        return
      end
    end
  end
end

local function finish_round(ctx)
  ctx.state.phase = 'finished'
  ctx.state.end_tick = ctx.world.tick
end

local function deliver(ctx, vehicle)
  local state = ctx.state
  local order = state.order
  local pilot = state.pilots[order.carrier]
  pilot.score = pilot.score + 1
  ctx.set_payload(vehicle, 0)
  ctx.despawn(order.parcel)
  if pilot.score >= ctx.config.target then
    state.order = nil
    finish_round(ctx)
  else
    open_order(ctx, order.number + 1)
  end
end

local function carry(ctx)
  local cfg, order = ctx.config, ctx.state.order
  local vehicle = ctx.vehicle(order.carrier)
  local parcel = ctx.entity(order.parcel)
  local b = vehicle.body
  ctx.place(parcel, b.px, b.py - cfg.carry_offset, b.pz, 0)

  local drop = cfg.drops[order.drop]
  local dx, dz = b.px - drop.x, b.pz - drop.z
  local inside = dx * dx + dz * dz <= cfg.drop_radius * cfg.drop_radius
  local low = b.py - ctx.world.ground_height <= cfg.drop_height
  if inside and low and speed_of(vehicle) <= cfg.handling_speed then
    deliver(ctx, vehicle)
  end
end

local function join(ctx, player_id, vehicle)
  local state = ctx.state
  local slot = grid.free_slot(state.pilots, #ctx.config.spawns)
  local spawn = ctx.config.spawns[slot]
  ctx.spawn(vehicle, spawn.x, spawn.y, spawn.z, math.rad(spawn.yaw), player_id)
  state.pilots[player_id] = { slot = slot, score = 0 }
  if state.phase == 'waiting' then
    state.phase = 'flying'
    state.start_tick = ctx.world.tick
  end
end

local function leave(ctx, player_id)
  local state = ctx.state
  if state.order and state.order.carrier == player_id then
    release_parcel(ctx)
  end
  local vehicle = ctx.vehicle(player_id)
  if vehicle then
    ctx.despawn(vehicle.id)
  end
  state.pilots[player_id] = nil
end

local function ahead(a, b)
  if a.score ~= b.score then
    return a.score > b.score
  end
  return a.player < b.player
end

local function standings(ctx)
  local rows = {}
  local players = ctx.players()
  for index = 1, #players do
    local pilot = ctx.state.pilots[players[index].id]
    if pilot then
      rows[#rows + 1] = { player = players[index].id, name = players[index].name, score = pilot.score }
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
  state.start_tick = 0
  state.end_tick = 0
  state.pilots = {}
end

local function step(ctx)
  local state = ctx.state
  if state.phase ~= 'flying' then
    return
  end
  if state.order.carrier == 0 then
    try_pickup(ctx, ctx.players())
  else
    carry(ctx)
  end
  local limit = math.floor(ctx.config.time_limit * ctx.tick_rate + 0.5)
  if state.phase == 'flying' and ctx.world.tick - state.start_tick >= limit then
    finish_round(ctx)
  end
end

local function on_event(ctx, event)
  local state = ctx.state
  if event.type == 'session_started' then
    open_order(ctx, 1)
  elseif event.type == 'player_joined' then
    join(ctx, event.player, event.vehicle)
  elseif event.type == 'player_left' then
    leave(ctx, event.player)
  elseif event.type == 'crash' then
    local vehicle = ctx.entity(event.entity)
    local pilot = vehicle and state.pilots[vehicle.owner]
    if not pilot then
      return
    end
    if state.order and state.order.carrier == vehicle.owner then
      release_parcel(ctx)
    end
    place_on_grid(ctx, vehicle, pilot.slot)
  end
end

local function draw_marker(ctx, pass, point, radius, color)
  pass:setColor(color[1], color[2], color[3])
  pass:cylinder(point.x, ctx.world.ground_height + MARKER_HEIGHT * 0.5, point.z,
    radius, MARKER_HEIGHT, math.pi / 2, 1, 0, 0)
end

local function draw(ctx, pass)
  local state, cfg, hud = ctx.state, ctx.config, ctx.hud
  local order = state.order
  local pilot = state.pilots and state.pilots[ctx.local_player]

  if order then
    if order.carrier == 0 then
      draw_marker(ctx, pass, cfg.pads[order.pad], cfg.pickup_radius, PAD_COLOR)
    else
      draw_marker(ctx, pass, cfg.drops[order.drop], cfg.drop_radius, DROP_COLOR)
    end
  end

  if state.phase == 'waiting' then
    hud:line('Waiting for pilots')
  elseif state.phase == 'finished' then
    hud:line('Round finished')
  elseif order then
    local remaining = cfg.time_limit - (ctx.world.tick - state.start_tick) * ctx.dt
    hud:line(('Time left %.0f s'):format(math.max(0, remaining)))
    if order.carrier == 0 then
      hud:line('Pick up the parcel at the blue pad')
    elseif order.carrier == ctx.local_player then
      hud:line('Set it down in the green zone')
    else
      hud:line('Another pilot has the parcel')
    end
  end
  if pilot then
    hud:line(('Delivered %d/%d'):format(pilot.score, cfg.target))
  end
end

local function finished(ctx)
  if ctx.state.phase ~= 'finished' then
    return false
  end
  return true, { standings = standings(ctx) }
end

return {
  id = 'delivery',
  load = load,
  step = step,
  on_event = on_event,
  draw = draw,
  finished = finished,
}

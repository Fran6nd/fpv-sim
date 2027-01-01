-- Race: fly every gate in order for a set number of laps. Fastest pilot wins.
--
-- Replicated state
--   phase               'waiting' | 'countdown' | 'racing' | 'finished'
--   start_tick          tick at which the race starts (valid from 'countdown')
--   first_finish_tick   tick the winner finished, 0 until then
--   pilots[player_id]   { slot, gate, lap, lap_start, last_lap, best_lap, finish }
--                       gate = index of the next gate to fly, lap = laps done,
--                       lap times and finish in ticks (0 = none yet)

local config = require 'src.util.config'
local grid = require 'src.sim.grid'
local world = require 'src.sim.world'

local POSE_SCHEMA = { x = 'number', y = 'number', z = 'number', yaw = 'number' }

local SCHEMA = {
  vehicles = 'table',
  laps = 'number',
  countdown = 'number',
  finish_grace = 'number',
  gate_radius = 'number',
  spawns = 'table',
  gates = 'table',
}

local GATE_THICKNESS = 0.12
local NEXT_GATE_COLOR = { 0.2, 1.0, 0.35 }
local GATE_COLOR = { 0.95, 0.55, 0.1 }

local function seconds(ctx, ticks)
  return ticks * ctx.dt
end

-- Validates the track and precomputes each gate's travel direction.
local function build_track(cfg)
  config.validate('data.modes.race', cfg, SCHEMA)
  if #cfg.spawns < 1 then
    error('config data.modes.race: needs at least one spawn', 0)
  end
  if #cfg.gates < 2 then
    error('config data.modes.race: needs at least two gates', 0)
  end
  if cfg.laps < 1 then
    error('config data.modes.race: laps must be >= 1', 0)
  end

  local gates = {}
  for index, gate in ipairs(cfg.gates) do
    config.validate(('data.modes.race gates[%d]'):format(index), gate, POSE_SCHEMA)
    local yaw = math.rad(gate.yaw)
    gates[index] = {
      x = gate.x, y = gate.y, z = gate.z,
      yaw = yaw,
      normal_x = -math.sin(yaw), normal_z = -math.cos(yaw),
      radius = gate.radius or cfg.gate_radius,
    }
  end
  for index, spawn in ipairs(cfg.spawns) do
    config.validate(('data.modes.race spawns[%d]'):format(index), spawn, POSE_SCHEMA)
  end
  return gates
end

local function place_on_grid(ctx, vehicle, slot)
  local spawn = ctx.config.spawns[slot]
  ctx.place(vehicle, spawn.x, spawn.y, spawn.z, math.rad(spawn.yaw))
end

-- Puts a crashed vehicle back at the last gate its pilot cleared, or on the
-- grid when they have not cleared one yet.
local function recover(ctx, vehicle, pilot)
  local gates = ctx.scratch.gates
  if pilot.lap == 0 and pilot.gate == 1 then
    place_on_grid(ctx, vehicle, pilot.slot)
    return
  end
  local cleared = pilot.gate - 1
  if cleared < 1 then
    cleared = #gates
  end
  local gate = gates[cleared]
  ctx.place(vehicle, gate.x, gate.y, gate.z, gate.yaw)
end

local function begin_countdown(ctx)
  local state = ctx.state
  state.phase = 'countdown'
  state.start_tick = ctx.world.tick + math.floor(ctx.config.countdown * ctx.tick_rate + 0.5)
  state.first_finish_tick = 0
end

local function join(ctx, player_id, vehicle)
  local state = ctx.state
  local slot = grid.free_slot(state.pilots, #ctx.config.spawns)
  local spawn = ctx.config.spawns[slot]
  ctx.spawn(vehicle, spawn.x, spawn.y, spawn.z, math.rad(spawn.yaw), player_id)
  state.pilots[player_id] = {
    slot = slot,
    gate = 1,
    lap = 0,
    lap_start = math.max(ctx.world.tick, state.start_tick),
    last_lap = 0,
    best_lap = 0,
    finish = 0,
  }
  if state.phase == 'waiting' then
    begin_countdown(ctx)
    state.pilots[player_id].lap_start = state.start_tick
  end
end

local function leave(ctx, player_id)
  local vehicle = ctx.vehicle(player_id)
  if vehicle then
    ctx.despawn(vehicle.id)
  end
  ctx.state.pilots[player_id] = nil
  if next(ctx.state.pilots) == nil then
    ctx.state.phase = 'waiting'
  end
end

local function complete_lap(ctx, pilot)
  local state = ctx.state
  local tick = ctx.world.tick
  pilot.lap = pilot.lap + 1
  pilot.last_lap = tick - pilot.lap_start
  if pilot.best_lap == 0 or pilot.last_lap < pilot.best_lap then
    pilot.best_lap = pilot.last_lap
  end
  pilot.lap_start = tick
  if pilot.lap >= ctx.config.laps then
    pilot.finish = tick
    if state.first_finish_tick == 0 then
      state.first_finish_tick = tick
    end
  end
end

local function track_progress(ctx, vehicle, pilot)
  local gates = ctx.scratch.gates
  local gate = gates[pilot.gate]
  local direction = world.crossed_disc(vehicle,
    gate.x, gate.y, gate.z, gate.normal_x, 0, gate.normal_z, gate.radius)
  if direction ~= 1 then
    return
  end
  if pilot.gate == #gates then
    pilot.gate = 1
    complete_lap(ctx, pilot)
  else
    pilot.gate = pilot.gate + 1
  end
end

local function race_is_over(ctx)
  local state = ctx.state
  local everyone_done = true
  for _, pilot in pairs(state.pilots) do
    if pilot.finish == 0 then
      everyone_done = false
    end
  end
  if everyone_done then
    return true
  end
  if state.first_finish_tick == 0 then
    return false
  end
  local grace = math.floor(ctx.config.finish_grace * ctx.tick_rate + 0.5)
  return ctx.world.tick >= state.first_finish_tick + grace
end

-- Ranking key: finishers by finish tick, then the rest by distance covered.
local function ahead(a, b)
  if (a.finish ~= 0) ~= (b.finish ~= 0) then
    return a.finish ~= 0
  end
  if a.finish ~= b.finish then
    return a.finish < b.finish
  end
  if a.lap ~= b.lap then
    return a.lap > b.lap
  end
  if a.gate ~= b.gate then
    return a.gate > b.gate
  end
  return a.player < b.player
end

local function standings(ctx)
  local rows = {}
  local players = ctx.players()
  for index = 1, #players do
    local player = players[index]
    local pilot = ctx.state.pilots[player.id]
    if pilot then
      rows[#rows + 1] = {
        player = player.id,
        name = player.name,
        finish = pilot.finish,
        lap = pilot.lap,
        gate = pilot.gate,
        time = pilot.finish ~= 0 and seconds(ctx, pilot.finish - ctx.state.start_tick) or nil,
        best_lap = pilot.best_lap ~= 0 and seconds(ctx, pilot.best_lap) or nil,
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
  ctx.scratch.gates = build_track(ctx.config)
  local state = ctx.state
  state.phase = 'waiting'
  state.start_tick = 0
  state.first_finish_tick = 0
  state.pilots = {}
end

local function step(ctx)
  local state = ctx.state
  if state.phase == 'waiting' or state.phase == 'finished' then
    return
  end

  local players = ctx.players()
  if state.phase == 'countdown' then
    if ctx.world.tick < state.start_tick then
      for index = 1, #players do
        local pilot = state.pilots[players[index].id]
        local vehicle = ctx.vehicle(players[index].id)
        if pilot and vehicle then
          place_on_grid(ctx, vehicle, pilot.slot)
        end
      end
      return
    end
    state.phase = 'racing'
  end

  for index = 1, #players do
    local pilot = state.pilots[players[index].id]
    local vehicle = ctx.vehicle(players[index].id)
    if pilot and vehicle and pilot.finish == 0 then
      track_progress(ctx, vehicle, pilot)
    end
  end

  if race_is_over(ctx) then
    state.phase = 'finished'
  end
end

local function on_event(ctx, event)
  if event.type == 'player_joined' then
    join(ctx, event.player, event.vehicle)
  elseif event.type == 'player_left' then
    leave(ctx, event.player)
  elseif event.type == 'crash' then
    local vehicle = ctx.entity(event.entity)
    local pilot = vehicle and ctx.state.pilots[vehicle.owner]
    if pilot then
      recover(ctx, vehicle, pilot)
    end
  end
end

local function draw_gates(ctx, pass, next_gate)
  local gates = ctx.scratch.gates
  for index = 1, #gates do
    local gate = gates[index]
    local color = index == next_gate and NEXT_GATE_COLOR or GATE_COLOR
    pass:setColor(color[1], color[2], color[3])
    pass:torus(gate.x, gate.y, gate.z, gate.radius + GATE_THICKNESS, GATE_THICKNESS, gate.yaw, 0, 1, 0)
  end
end

local function draw(ctx, pass)
  local state = ctx.state
  local pilot = state.pilots and state.pilots[ctx.local_player]
  draw_gates(ctx, pass, pilot and pilot.finish == 0 and pilot.gate or 0)

  local hud = ctx.hud
  local tick = ctx.world.tick
  if state.phase == 'waiting' then
    hud:line('Waiting for pilots')
  elseif state.phase == 'countdown' then
    hud:line(('Start in %.1f'):format(math.max(0, seconds(ctx, state.start_tick - tick))))
  elseif state.phase == 'finished' then
    hud:line('Race finished')
  end
  if not pilot then
    return
  end

  hud:line(('Lap %d/%d   Gate %d/%d'):format(
    math.min(pilot.lap + 1, ctx.config.laps), ctx.config.laps, pilot.gate, #ctx.scratch.gates))
  if pilot.finish ~= 0 then
    hud:line(('Finished in %.2f s'):format(seconds(ctx, pilot.finish - state.start_tick)))
  elseif state.phase == 'racing' then
    hud:line(('Lap time %.2f s'):format(math.max(0, seconds(ctx, tick - pilot.lap_start))))
  end
  if pilot.best_lap ~= 0 then
    hud:line(('Best lap %.2f s'):format(seconds(ctx, pilot.best_lap)))
  end
end

local function finished(ctx)
  if ctx.state.phase ~= 'finished' then
    return false
  end
  return true, { standings = standings(ctx) }
end

return {
  id = 'race',
  load = load,
  step = step,
  on_event = on_event,
  draw = draw,
  finished = finished,
}

-- Authoritative game session: one world, one mode, the players in it, advanced
-- one fixed tick at a time. Used by the dedicated server and by offline play;
-- it knows nothing about networking or rendering.
--
-- Events delivered to mode.on_event:
--   { type = 'session_started' }              after load, and after each reset
--   { type = 'player_joined', player = id, vehicle = kind }
--   { type = 'player_left', player = id }
--   { type = 'crash', entity = id, speed = n } from the world

local config = require 'src.util.config'
local context = require 'src.sim.context'
local maps = require 'src.sim.maps'
local modes = require 'src.modes'
local world = require 'src.sim.world'

local session = {}

local SETTINGS_SCHEMA = {
  tick_rate = 'number',
  max_players = 'number',
  restart_delay = 'number',
  world = 'table',
}

local function announce(s, player)
  s.mode.on_event(s.ctx, { type = 'player_joined', player = player.id, vehicle = player.vehicle })
end

-- The vehicle kind a player gets: their request when the mode allows it,
-- otherwise the mode's default (the first of its `vehicles`).
local function allowed_vehicle(s, requested)
  local vehicles = s.ctx.config.vehicles
  for index = 1, #vehicles do
    if vehicles[index] == requested then
      return requested
    end
  end
  return vehicles[1]
end

-- Builds a fresh world and loads the mode into it. The tick counter carries
-- over from the previous world so ticks never run backwards for observers; the
-- terrain, which nothing changes, is shared by every world of the session.
local function start(s)
  local tick = s.world and s.world.tick or 0
  s.world = world.new(s.settings.world, s.terrain)
  s.world.tick = tick
  s.ctx.world = s.world
  s.ctx.state = {}
  s.ctx.scratch = {}
  s.finished = false
  s.result = nil
  s.restart_tick = nil
  s.mode.load(s.ctx)
  s.mode.on_event(s.ctx, { type = 'session_started' })
  for index = 1, #s.players do
    announce(s, s.players[index])
  end
end

-- options: mode (id string), settings (data/game.lua table), map (optional
-- name from data/maps.lua, flown instead of the map the mode's data names).
function session.new(options)
  local settings = config.validate('game settings', options.settings, SETTINGS_SCHEMA)
  local mode = modes.load(options.mode)
  local s = {
    settings = settings,
    mode = mode,
    -- Name of the picked map, nil when the mode flies its own.
    map = options.map,
    dt = 1 / settings.tick_rate,
    players = {},
    next_player_id = 1,
    finished = false,
    result = nil,
  }
  local mode_config = modes.config(options.mode)
  if type(mode_config.vehicles) ~= 'table' or #mode_config.vehicles == 0 then
    error(("config data.modes.%s: 'vehicles' must list at least one vehicle kind"):format(options.mode), 0)
  end
  s.terrain = maps.terrain(options.mode, mode_config, options.map)
  s.ctx = context.new({
    config = mode_config,
    authoritative = true,
    tick_rate = settings.tick_rate,
    players = function() return s.players end,
  })
  start(s)
  return s
end

function session.is_full(s)
  return #s.players >= s.settings.max_players
end

-- vehicle: the kind the player asks to fly; may be nil for the mode's default.
function session.add_player(s, name, vehicle)
  if session.is_full(s) then
    error('session: cannot add a player to a full session', 2)
  end
  local player = { id = s.next_player_id, name = name, vehicle = allowed_vehicle(s, vehicle) }
  s.next_player_id = s.next_player_id + 1
  s.players[#s.players + 1] = player
  announce(s, player)
  return player.id
end

function session.remove_player(s, player_id)
  for index = 1, #s.players do
    if s.players[index].id == player_id then
      table.remove(s.players, index)
      s.mode.on_event(s.ctx, { type = 'player_left', player = player_id })
      return
    end
  end
  error(('session: unknown player %s'):format(tostring(player_id)), 2)
end

-- Routes stick input to the vehicle the player currently flies, if any.
function session.set_input(s, player_id, throttle, roll, pitch, yaw)
  local vehicle = world.vehicle_of(s.world, player_id)
  if vehicle then
    world.set_input(vehicle, throttle, roll, pitch, yaw)
  end
end

-- Advances the session by one fixed tick: physics first, then the events it
-- raised, then the mode, so the mode always judges the movement of this tick.
-- Returns 'finished' on the tick the
-- mode ends (s.result then holds its result), 'restarted' on the tick the mode
-- starts over after the restart delay, and nil otherwise.
function session.step(s)
  local ctx, mode, w = s.ctx, s.mode, s.world
  world.step(w, s.dt)
  for index = 1, w.event_count do
    mode.on_event(ctx, w.events[index])
  end
  world.clear_events(w)
  mode.step(ctx, s.dt)

  if s.finished then
    if w.tick >= s.restart_tick then
      start(s)
      return 'restarted'
    end
    return nil
  end

  local finished, result = mode.finished(ctx)
  if finished then
    s.finished = true
    s.result = result
    s.restart_tick = w.tick + math.floor(s.settings.restart_delay * s.settings.tick_rate + 0.5)
    return 'finished'
  end
  return nil
end

return session

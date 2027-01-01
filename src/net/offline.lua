-- Offline play: an authoritative session running inside the client process,
-- with one local player. Exposes the same surface as net/client.lua so the
-- client app does not care which one it is driving.

local session = require 'src.sim.session'

local offline = {}

local Offline = {}
Offline.__index = Offline

-- options: mode (id), name, vehicle (kind to fly), settings (data/game.lua
-- table), map (optional name from data/maps.lua to fly instead of the mode's).
function offline.new(options)
  local s = session.new({ mode = options.mode, settings = options.settings, map = options.map })
  local player = session.add_player(s, options.name, options.vehicle)
  s.ctx.local_player = player
  return setmetatable({
    status = 'joined',
    reason = nil,
    session = s,
    player = player,
    mode = s.mode,
    ctx = s.ctx,
    world = s.world,
  }, Offline)
end

function Offline:poll()
end

function Offline:tick(throttle, roll, pitch, yaw)
  local s = self.session
  session.set_input(s, self.player, throttle, roll, pitch, yaw)
  session.step(s)
  self.world = s.world
end

function Offline:pose(entity)
  local b = entity.body
  return b.px, b.py, b.pz, b.qx, b.qy, b.qz, b.qw
end

function Offline:close()
end

return offline

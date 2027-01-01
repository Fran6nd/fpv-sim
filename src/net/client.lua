-- Network client: mirrors the server's world, predicts the local vehicle and
-- interpolates everyone else.
--
-- Prediction: every local tick the input is applied to the local vehicle at
-- once and remembered. Each snapshot says which input the server had applied
-- last; the vehicle is reset to the server's state and the inputs after that
-- one are replayed on top.
--
-- Exposes the same surface as net/offline.lua, which the client app is written
-- against: status, world, ctx, mode, player, poll, tick, pose, close.

local config = require 'src.util.config'
local context = require 'src.sim.context'
local maps = require 'src.sim.maps'
local modes = require 'src.modes'
local protocol = require 'src.net.protocol'
local quat = require 'src.util.quat'
local replication = require 'src.sim.replication'
local world = require 'src.sim.world'

local client = {}

local SERVER_PEER_UNKNOWN = -1
-- Seconds of unacknowledged input kept for replay before the oldest is dropped.
local PENDING_SECONDS = 2

local NET_SCHEMA = {
  snapshot_history = 'number',
  input_redundancy = 'number',
  connect_timeout = 'number',
}

local Client = {}
Client.__index = Client

-- options: transport (already connecting), name, vehicle (kind the pilot wants
-- to fly), settings (data/game.lua table).
function client.new(options)
  local net = config.validate('game settings net', options.settings.net, NET_SCHEMA)
  return setmetatable({
    status = 'connecting',
    reason = nil,
    transport = options.transport,
    settings = options.settings,
    net = net,
    name = options.name:sub(1, protocol.MAX_NAME_LENGTH),
    vehicle = options.vehicle,
    server = SERVER_PEER_UNKNOWN,
    player = nil,
    mode = nil,
    -- Name of the map the server picked, nil when it flies the mode's own.
    map = nil,
    ctx = nil,
    world = nil,
    dt = nil,
    history = replication.history(net.snapshot_history),
    previous = nil,
    current = nil,
    snapshot_interval = nil,
    since_snapshot = 0,
    waited = 0,
    pending = {},
    seq = 0,
  }, Client)
end

local function handle_welcome(self, message)
  if self.status ~= 'connecting' then
    error('WELCOME received twice', 0)
  end
  self.player = message.player
  self.mode = modes.load(message.mode)
  self.dt = 1 / message.tick_rate
  self.snapshot_interval = message.snapshot_every * self.dt
  -- The map is chosen the way the server chose it (the one it picked by name,
  -- else the mode's own) and loaded from the same data files, so prediction
  -- collides with the terrain the server simulates.
  local mode_config = modes.config(message.mode)
  self.map = message.map
  self.world = world.new(self.settings.world, maps.terrain(message.mode, mode_config, message.map))
  self.ctx = context.new({
    world = self.world,
    config = mode_config,
    authoritative = false,
    tick_rate = message.tick_rate,
    players = function() return {} end,
  })
  self.ctx.local_player = self.player
  self.mode.load(self.ctx)
  self.status = 'joined'
end

local function drop_acknowledged(self, ack_seq)
  local pending = self.pending
  local keep_from = 1
  while pending[keep_from] and pending[keep_from].seq <= ack_seq do
    keep_from = keep_from + 1
  end
  if keep_from > 1 then
    local count = #pending
    for index = keep_from, count do
      pending[index - keep_from + 1] = pending[index]
    end
    for index = count - keep_from + 2, count do
      pending[index] = nil
    end
  end
end

-- Re-applies the inputs the server has not seen yet to the local vehicle.
local function replay_pending(self)
  local vehicle = world.vehicle_of(self.world, self.player)
  if not vehicle then
    return
  end
  for index = 1, #self.pending do
    local input = self.pending[index]
    world.set_input(vehicle, input.throttle, input.roll, input.pitch, input.yaw)
    world.step_entity(self.world, vehicle, self.dt)
  end
end

local function handle_snapshot(self, message)
  if self.status ~= 'joined' then
    error('SNAPSHOT before WELCOME', 0)
  end
  local delta = message.delta
  if self.current and delta.tick <= self.current.tick then
    return
  end
  local base = nil
  if delta.base_tick ~= 0 then
    base = self.history:get(delta.base_tick)
    if not base then
      return
    end
  end

  local snapshot = replication.apply(base, delta)
  self.history:put(snapshot)
  self.previous = self.current
  self.current = snapshot
  self.since_snapshot = 0

  replication.restore(self.world, snapshot)
  drop_acknowledged(self, message.ack_seq)
  replay_pending(self)
end

local function handle_state(self, message)
  if self.status ~= 'joined' then
    error('STATE before WELCOME', 0)
  end
  if type(message.state) ~= 'table' then
    error('STATE does not carry a table', 0)
  end
  self.ctx.state = message.state
end

local function handle_reject(self, message)
  self.status = 'rejected'
  self.reason = message.reason
end

local HANDLERS = {
  [protocol.WELCOME] = handle_welcome,
  [protocol.SNAPSHOT] = handle_snapshot,
  [protocol.STATE] = handle_state,
  [protocol.REJECT] = handle_reject,
}

local function handle_packet(self, data)
  local message = protocol.decode(data)
  local handler = HANDLERS[message.type]
  if not handler then
    error(('unexpected message type %d'):format(message.type), 0)
  end
  handler(self, message)
end

local function fail(self, reason)
  self.status = 'disconnected'
  self.reason = reason
end

-- Processes network traffic. elapsed: seconds since the previous call.
function Client:poll(elapsed)
  self.since_snapshot = self.since_snapshot + elapsed
  if self.status == 'connecting' then
    self.waited = self.waited + elapsed
    if self.waited > self.net.connect_timeout then
      fail(self, 'no answer from the server')
      return
    end
  end

  while self.status == 'connecting' or self.status == 'joined' do
    local kind, peer, data = self.transport:poll()
    if not kind then
      return
    end
    if kind == 'connect' then
      self.server = peer
      self.transport:send(peer, protocol.hello(self.name, self.vehicle), true)
      self.transport:flush()
    elseif kind == 'disconnect' then
      if self.status ~= 'rejected' then
        fail(self, 'connection closed by the server')
      end
    elseif kind == 'receive' then
      local ok, problem = pcall(handle_packet, self, data)
      if not ok then
        fail(self, ('bad data from the server: %s'):format(tostring(problem)))
      end
    end
  end
end

-- Runs one local simulation tick with the pilot's current stick positions.
function Client:tick(throttle, roll, pitch, yaw)
  if self.status ~= 'joined' then
    return
  end
  throttle, roll, pitch, yaw = protocol.quantize_input(throttle, roll, pitch, yaw)
  self.seq = self.seq + 1
  local pending = self.pending
  pending[#pending + 1] = { seq = self.seq, throttle = throttle, roll = roll, pitch = pitch, yaw = yaw }
  local limit = math.floor(PENDING_SECONDS / self.dt)
  while #pending > limit do
    table.remove(pending, 1)
  end

  local vehicle = world.vehicle_of(self.world, self.player)
  if vehicle then
    world.set_input(vehicle, throttle, roll, pitch, yaw)
    world.step_entity(self.world, vehicle, self.dt)
  end

  local last = #pending
  local first = math.max(1, last - self.net.input_redundancy + 1)
  local ack_tick = self.current and self.current.tick or 0
  self.transport:send(self.server, protocol.input(ack_tick, pending, first, last), false)
  self.transport:flush()
end

-- Pose to draw an entity at: position then orientation quaternion. The local
-- vehicle is shown where prediction has it; everything else glides from its
-- previous snapshot to the newest one.
function Client:pose(entity)
  local b = entity.body
  local from = self.previous and self.previous.by_id[entity.id]
  if entity.owner == self.player or not from then
    return b.px, b.py, b.pz, b.qx, b.qy, b.qz, b.qw
  end
  local t = self.since_snapshot / self.snapshot_interval
  if t > 1 then
    t = 1
  end
  local a = from.body
  local qx, qy, qz, qw = quat.nlerp(a.qx, a.qy, a.qz, a.qw, b.qx, b.qy, b.qz, b.qw, t)
  return a.px + (b.px - a.px) * t,
         a.py + (b.py - a.py) * t,
         a.pz + (b.pz - a.pz) * t,
         qx, qy, qz, qw
end

function Client:close()
  self.transport:close()
end

return client

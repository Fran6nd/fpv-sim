-- Authoritative network server: owns a session, feeds it the clients' inputs
-- and sends every client snapshots of the result. Written against the transport
-- interface (see net/transport.lua), so it runs the same over ENet and in tests.

local bytes = require 'src.util.bytes'
local config = require 'src.util.config'
local log = require 'src.util.log'
local protocol = require 'src.net.protocol'
local replication = require 'src.sim.replication'
local session = require 'src.sim.session'

local server = {}

local NET_SCHEMA = {
  snapshot_every = 'number',
  snapshot_history = 'number',
  input_buffer = 'number',
}

local Server = {}
Server.__index = Server

-- options: session, transport, settings (data/game.lua table).
function server.new(options)
  local net = config.validate('game settings net', options.settings.net, NET_SCHEMA)
  return setmetatable({
    session = options.session,
    transport = options.transport,
    settings = options.settings,
    net = net,
    clients = {},
    history = replication.history(net.snapshot_history),
    encoded_state = nil,
  }, Server)
end

local function by_peer(a, b)
  return a.peer < b.peer
end

local function find_client(self, peer)
  for index = 1, #self.clients do
    if self.clients[index].peer == peer then
      return self.clients[index], index
    end
  end
  return nil
end

local function add_client(self, peer)
  local client = {
    peer = peer,
    player = nil,
    inputs = {},
    queued_seq = 0,
    applied_seq = 0,
    ack_tick = 0,
    sent_state = nil,
  }
  self.clients[#self.clients + 1] = client
  table.sort(self.clients, by_peer)
  return client
end

local function remove_client(self, peer)
  local client, index = find_client(self, peer)
  if not client then
    return
  end
  table.remove(self.clients, index)
  if client.player then
    session.remove_player(self.session, client.player)
    log.info('player %d left', client.player)
  end
end

local function sanitize_name(name)
  local clean = name:gsub('[^%w _%-]', ''):sub(1, protocol.MAX_NAME_LENGTH)
  if clean == '' then
    return 'pilot'
  end
  return clean
end

local function handle_hello(self, client, message)
  if client.player then
    error('HELLO from a client that already joined', 0)
  end
  if message.version ~= protocol.VERSION then
    self.transport:send(client.peer, protocol.reject(
      ('protocol version %d, server speaks %d'):format(message.version, protocol.VERSION)), true)
    self.transport:disconnect(client.peer)
    return
  end
  if session.is_full(self.session) then
    self.transport:send(client.peer, protocol.reject('server is full'), true)
    self.transport:disconnect(client.peer)
    return
  end

  local name = sanitize_name(message.name)
  client.player = session.add_player(self.session, name, message.vehicle)
  self.transport:send(client.peer, protocol.welcome(
    client.player, self.session.mode.id, self.session.map, self.settings.tick_rate, self.net.snapshot_every),
    true)
  log.info("player %d joined as '%s'", client.player, name)
end

local function handle_input(self, client, message)
  if not client.player then
    error('INPUT before HELLO', 0)
  end
  if message.ack_tick > client.ack_tick then
    client.ack_tick = message.ack_tick
  end
  for index = 1, #message.inputs do
    local input = message.inputs[index]
    if input.seq > client.queued_seq then
      client.inputs[#client.inputs + 1] = input
      client.queued_seq = input.seq
    end
  end
  while #client.inputs > self.net.input_buffer do
    table.remove(client.inputs, 1)
  end
end

local HANDLERS = {
  [protocol.HELLO] = handle_hello,
  [protocol.INPUT] = handle_input,
}

local function handle_packet(self, client, data)
  local message = protocol.decode(data)
  local handler = HANDLERS[message.type]
  if not handler then
    error(('unexpected message type %d'):format(message.type), 0)
  end
  handler(self, client, message)
end

-- Drains the transport: connections, disconnections and packets. A client that
-- sends anything malformed is disconnected.
function Server:poll()
  while true do
    local kind, peer, data = self.transport:poll()
    if not kind then
      return
    end
    if kind == 'connect' then
      add_client(self, peer)
    elseif kind == 'disconnect' then
      remove_client(self, peer)
    elseif kind == 'receive' then
      local client = find_client(self, peer)
      if client then
        local ok, problem = pcall(handle_packet, self, client, data)
        if not ok then
          log.warn('dropping peer %d: %s', peer, tostring(problem))
          self.transport:disconnect(peer)
          remove_client(self, peer)
        end
      end
    end
  end
end

-- Hands each player their next queued input. With none queued the vehicle
-- keeps flying on the last input it had.
local function apply_inputs(self)
  for index = 1, #self.clients do
    local client = self.clients[index]
    local input = client.player and table.remove(client.inputs, 1)
    if input then
      client.applied_seq = input.seq
      session.set_input(self.session, client.player, input.throttle, input.roll, input.pitch, input.yaw)
    end
  end
end

local function send_snapshots(self)
  local snapshot = replication.capture(self.session.world, self.history:latest())
  self.history:put(snapshot)
  local encoded_state = bytes.encode_value(self.session.ctx.state)

  for index = 1, #self.clients do
    local client = self.clients[index]
    if client.player then
      if client.sent_state ~= encoded_state then
        self.transport:send(client.peer, protocol.state(encoded_state), true)
        client.sent_state = encoded_state
      end
      local base = client.ack_tick ~= 0 and self.history:get(client.ack_tick) or nil
      local delta = replication.diff(base, snapshot)
      self.transport:send(client.peer, protocol.snapshot(client.applied_seq, delta), false)
    end
  end
  self.transport:flush()
end

local function log_result(result)
  local rows = result and result.standings
  if not rows then
    return
  end
  for place = 1, #rows do
    local row = rows[place]
    log.info('  %d. %s', place, tostring(row.name))
  end
end

-- Advances the simulation by one fixed tick and replicates it when due.
function Server:tick()
  local s = self.session
  apply_inputs(self)
  local outcome = session.step(s)
  if outcome == 'finished' then
    log.info("mode '%s' finished at tick %d", s.mode.id, s.world.tick)
    log_result(s.result)
  elseif outcome == 'restarted' then
    log.info("mode '%s' restarted at tick %d", s.mode.id, s.world.tick)
  end
  if s.world.tick % self.net.snapshot_every == 0 then
    send_snapshots(self)
  end
end

function Server:player_count()
  return #self.session.players
end

function Server:close()
  self.transport:close()
end

return server

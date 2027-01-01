-- LAN discovery: finding servers on the local network without knowing their
-- addresses. A client broadcasts a PROBE datagram to the discovery port; every
-- server that hears it answers the sender with an ANNOUNCE describing itself.
--
--   PROBE     client -> broadcast   magic, discovery version
--   ANNOUNCE  server -> client      magic, discovery version, game port, players,
--                                   max players, name, mode, map, release version
--
-- Both start with the four bytes 'FPVD' and a message type. The server's
-- address is the one its ANNOUNCE arrives from, never a field of the message.
--
-- This module holds the message layouts and the two ends, written against a
-- datagram socket with this interface (the native `udp` module provides it,
-- see native/udp/):
--
--   socket:send(data, host, port) -> true, or nil and a message
--   socket:receive()             -> data, host, port   (nil when nothing waits)
--   socket:close()

local bytes = require 'src.util.bytes'

local discovery = {}

discovery.VERSION = 1
discovery.PROBE = 1
discovery.ANNOUNCE = 2

local MAGIC = 'FPVD'
local BROADCAST_ADDRESS = '255.255.255.255'
-- Datagrams handled per poll, so a flood cannot stall the caller's loop.
local MAX_DATAGRAMS_PER_POLL = 32

local TEXT_FIELDS = { 'name', 'mode', 'map', 'version' }

local function check_info(info)
  for _, field in ipairs(TEXT_FIELDS) do
    if type(info[field]) ~= 'string' or #info[field] > 255 then
      error(("discovery: '%s' must be a string of at most 255 bytes"):format(field), 3)
    end
  end
end

function discovery.probe()
  return bytes.writer():raw(MAGIC):u8(discovery.PROBE):u8(discovery.VERSION):finish()
end

-- info: { name, port, mode, map, players, max_players, version }.
function discovery.announce(info)
  check_info(info)
  return bytes.writer()
    :raw(MAGIC):u8(discovery.ANNOUNCE):u8(discovery.VERSION)
    :u16(info.port):u16(info.players):u16(info.max_players)
    :str8(info.name):str8(info.mode):str8(info.map):str8(info.version)
    :finish()
end

local DECODERS = {
  [discovery.PROBE] = function()
    return { type = discovery.PROBE }
  end,

  [discovery.ANNOUNCE] = function(reader)
    return {
      type = discovery.ANNOUNCE,
      port = reader:u16(),
      players = reader:u16(),
      max_players = reader:u16(),
      name = reader:str8(),
      mode = reader:str8(),
      map = reader:str8(),
      version = reader:str8(),
    }
  end,
}

-- Decodes one datagram. Raises on anything that is not a discovery message of
-- this version; anyone may send to the discovery port, so callers drop those.
function discovery.decode(data)
  if type(data) ~= 'string' or data:sub(1, #MAGIC) ~= MAGIC then
    error('discovery: not a discovery datagram', 0)
  end
  local reader = bytes.reader(data:sub(#MAGIC + 1))
  local kind = reader:u8()
  local decoder = DECODERS[kind]
  if not decoder then
    error(('discovery: unknown message type %d'):format(kind), 0)
  end
  local wire_version = reader:u8()
  if wire_version ~= discovery.VERSION then
    error(('discovery: version %d, expected %d'):format(wire_version, discovery.VERSION), 0)
  end
  local message = decoder(reader)
  if not reader:at_end() then
    error(('discovery: trailing bytes after message type %d'):format(kind), 0)
  end
  return message
end

---------------------------------------------------------------------------------
-- Responder: the server's end
---------------------------------------------------------------------------------

local Responder = {}
Responder.__index = Responder

-- options: socket (bound to the discovery port), info (function returning the
-- table discovery.announce takes, called for each answer).
function discovery.responder(options)
  if type(options.info) ~= 'function' then
    error('discovery: responder needs an info function', 2)
  end
  return setmetatable({ socket = options.socket, info = options.info }, Responder)
end

-- Answers the probes that arrived since the last call. Returns how many.
function Responder:poll()
  local answered = 0
  for _ = 1, MAX_DATAGRAMS_PER_POLL do
    local data, host, port = self.socket:receive()
    if not data then
      break
    end
    local ok, message = pcall(discovery.decode, data)
    if ok and message.type == discovery.PROBE then
      self.socket:send(discovery.announce(self.info()), host, port)
      answered = answered + 1
    end
  end
  return answered
end

function Responder:close()
  self.socket:close()
end

---------------------------------------------------------------------------------
-- Scanner: the client's end
---------------------------------------------------------------------------------

local Scanner = {}
Scanner.__index = Scanner

-- options: socket (broadcast enabled), port (discovery port to probe),
-- interval (seconds between probes), expiry (seconds after its last answer a
-- server is dropped from the list).
function discovery.scanner(options)
  if type(options.port) ~= 'number' or type(options.interval) ~= 'number' or type(options.expiry) ~= 'number' then
    error('discovery: scanner needs a port, an interval and an expiry', 2)
  end
  return setmetatable({
    socket = options.socket,
    port = options.port,
    interval = options.interval,
    expiry = options.expiry,
    since_probe = options.interval,
    found = {},
    -- Why the latest probe could not be sent, or nil when it went out.
    problem = nil,
  }, Scanner)
end

local function by_address(a, b)
  return a.address < b.address
end

local function remember(self, message, host)
  local address = ('%s:%d'):format(host, message.port)
  local server = self.found[address]
  if not server then
    server = { address = address, host = host }
    self.found[address] = server
  end
  server.port = message.port
  server.name = message.name
  server.mode = message.mode
  server.map = message.map
  server.version = message.version
  server.players = message.players
  server.max_players = message.max_players
  server.age = 0
end

-- Sends a probe when one is due, collects the answers and forgets servers that
-- stopped answering. elapsed: seconds since the previous call.
function Scanner:update(elapsed)
  self.since_probe = self.since_probe + elapsed
  if self.since_probe >= self.interval then
    self.since_probe = 0
    local sent, problem = self.socket:send(discovery.probe(), BROADCAST_ADDRESS, self.port)
    self.problem = not sent and problem or nil
  end

  for address, server in pairs(self.found) do
    server.age = server.age + elapsed
    if server.age > self.expiry then
      self.found[address] = nil
    end
  end

  for _ = 1, MAX_DATAGRAMS_PER_POLL do
    local data, host = self.socket:receive()
    if not data then
      break
    end
    local ok, message = pcall(discovery.decode, data)
    if ok and message.type == discovery.ANNOUNCE then
      remember(self, message, host)
    end
  end
end

-- The servers heard from recently, ordered by address. Each is { address,
-- host, port, name, mode, map, version, players, max_players }.
function Scanner:servers()
  local list = {}
  for _, server in pairs(self.found) do
    list[#list + 1] = server
  end
  table.sort(list, by_address)
  return list
end

function Scanner:close()
  self.socket:close()
end

return discovery

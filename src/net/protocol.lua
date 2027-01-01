-- Wire protocol: message layouts shared by the server and the client.
--
--   HELLO     client -> server, reliable    version, pilot name, vehicle wanted
--   WELCOME   server -> client, reliable    player id, mode, picked map, tick rates
--   REJECT    server -> client, reliable    reason
--   INPUT     client -> server, unreliable  newest snapshot held + recent inputs
--   SNAPSHOT  server -> client, unreliable  last input applied + entity delta
--   STATE     server -> client, reliable    the mode's replicated state

local bytes = require 'src.util.bytes'
local replication = require 'src.sim.replication'

local protocol = {}

protocol.VERSION = 2

protocol.HELLO = 1
protocol.WELCOME = 2
protocol.REJECT = 3
protocol.INPUT = 4
protocol.SNAPSHOT = 5
protocol.STATE = 6

protocol.MAX_NAME_LENGTH = 24

local NO_MAP = ''
local THROTTLE_STEPS = 255
local STICK_STEPS = 32767

local floor = math.floor

local function clamp(x, low, high)
  if x ~= x or x < low then return low end
  if x > high then return high end
  return x
end

-- Snaps stick values to what the wire can carry. The client predicts with the
-- snapped values so its simulation sees exactly the input the server will.
function protocol.quantize_input(throttle, roll, pitch, yaw)
  return floor(clamp(throttle, 0, 1) * THROTTLE_STEPS + 0.5) / THROTTLE_STEPS,
         floor(clamp(roll, -1, 1) * STICK_STEPS + 0.5) / STICK_STEPS,
         floor(clamp(pitch, -1, 1) * STICK_STEPS + 0.5) / STICK_STEPS,
         floor(clamp(yaw, -1, 1) * STICK_STEPS + 0.5) / STICK_STEPS
end

function protocol.hello(name, vehicle)
  return bytes.writer():u8(protocol.HELLO):u16(protocol.VERSION):str8(name):str8(vehicle):finish()
end

-- map: name of the map the server picked over the mode's own (data/maps.lua),
-- or nil; it travels as the empty string, which no map is named.
function protocol.welcome(player, mode, map, tick_rate, snapshot_every)
  return bytes.writer()
    :u8(protocol.WELCOME):u16(player):str8(mode):str8(map or NO_MAP):u16(tick_rate):u8(snapshot_every)
    :finish()
end

function protocol.reject(reason)
  return bytes.writer():u8(protocol.REJECT):str8(reason):finish()
end

-- inputs: array of { seq, throttle, roll, pitch, yaw } with consecutive seq,
-- oldest first. Sends entries first..last.
function protocol.input(ack_tick, inputs, first, last)
  local writer = bytes.writer()
  writer:u8(protocol.INPUT):u32(ack_tick):u32(inputs[first].seq):u8(last - first + 1)
  for index = first, last do
    local input = inputs[index]
    writer:u8(floor(input.throttle * THROTTLE_STEPS + 0.5))
    writer:i16(floor(input.roll * STICK_STEPS + 0.5))
    writer:i16(floor(input.pitch * STICK_STEPS + 0.5))
    writer:i16(floor(input.yaw * STICK_STEPS + 0.5))
  end
  return writer:finish()
end

function protocol.snapshot(ack_seq, delta)
  local writer = bytes.writer()
  writer:u8(protocol.SNAPSHOT):u32(ack_seq)
  return replication.write(writer, delta):finish()
end

-- encoded_state: the mode state already run through bytes.encode_value.
function protocol.state(encoded_state)
  return bytes.writer():u8(protocol.STATE):raw(encoded_state):finish()
end

local function picked_map(name)
  if name == NO_MAP then
    return nil
  end
  return name
end

local function stick(reader)
  return clamp(reader:i16() / STICK_STEPS, -1, 1)
end

local DECODERS = {
  [protocol.HELLO] = function(reader)
    return { type = protocol.HELLO, version = reader:u16(), name = reader:str8(), vehicle = reader:str8() }
  end,

  [protocol.WELCOME] = function(reader)
    return {
      type = protocol.WELCOME,
      player = reader:u16(),
      mode = reader:str8(),
      map = picked_map(reader:str8()),
      tick_rate = reader:u16(),
      snapshot_every = reader:u8(),
    }
  end,

  [protocol.REJECT] = function(reader)
    return { type = protocol.REJECT, reason = reader:str8() }
  end,

  [protocol.INPUT] = function(reader)
    local message = { type = protocol.INPUT, ack_tick = reader:u32(), inputs = {} }
    local first_seq = reader:u32()
    for index = 1, reader:u8() do
      message.inputs[index] = {
        seq = first_seq + index - 1,
        throttle = reader:u8() / THROTTLE_STEPS,
        roll = stick(reader),
        pitch = stick(reader),
        yaw = stick(reader),
      }
    end
    return message
  end,

  [protocol.SNAPSHOT] = function(reader)
    return { type = protocol.SNAPSHOT, ack_seq = reader:u32(), delta = replication.read(reader) }
  end,

  [protocol.STATE] = function(reader)
    return { type = protocol.STATE, state = reader:value() }
  end,
}

-- Decodes one packet. Raises on anything malformed; callers treat that as a
-- protocol violation by the sender.
function protocol.decode(data)
  local reader = bytes.reader(data)
  local kind = reader:u8()
  local decoder = DECODERS[kind]
  if not decoder then
    error(('protocol: unknown message type %d'):format(kind), 0)
  end
  local message = decoder(reader)
  if not reader:at_end() then
    error(('protocol: %d trailing bytes after message type %d'):format(reader.size - reader.pos + 1, kind), 0)
  end
  return message
end

return protocol

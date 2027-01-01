local protocol = require 'src.net.protocol'
local replication = require 'src.sim.replication'

describe('protocol', function()
  it('round-trips HELLO, WELCOME and REJECT', function()
    assert.are.same(
      { type = protocol.HELLO, version = protocol.VERSION, name = 'ann', vehicle = 'avata2' },
      protocol.decode(protocol.hello('ann', 'avata2')))
    assert.are.same(
      { type = protocol.WELCOME, player = 3, mode = 'race', tick_rate = 120, snapshot_every = 2 },
      protocol.decode(protocol.welcome(3, 'race', nil, 120, 2)))
    assert.are.same(
      { type = protocol.WELCOME, player = 3, mode = 'race', map = 'hills', tick_rate = 120, snapshot_every = 2 },
      protocol.decode(protocol.welcome(3, 'race', 'hills', 120, 2)))
    assert.are.same(
      { type = protocol.REJECT, reason = 'server is full' },
      protocol.decode(protocol.reject('server is full')))
  end)

  it('quantizes sticks to values that survive the wire unchanged', function()
    local throttle, roll, pitch, yaw = protocol.quantize_input(0.3337, -0.12345, 0.98765, 0)
    local inputs = { { seq = 9, throttle = throttle, roll = roll, pitch = pitch, yaw = yaw } }
    local decoded = protocol.decode(protocol.input(44, inputs, 1, 1)).inputs[1]
    assert.are.same({ seq = 9, throttle = throttle, roll = roll, pitch = pitch, yaw = yaw }, decoded)
    assert.is_true(math.abs(throttle - 0.3337) < 1 / 255)
    assert.is_true(math.abs(roll + 0.12345) < 1 / 32767)
  end)

  it('clamps wild stick values, including NaN', function()
    assert.are.same({ 1, -1, 1, 0 }, { protocol.quantize_input(9, -9, 2, 0) })
    local throttle, roll = protocol.quantize_input(0 / 0, 0 / 0, 0, 0)
    assert.are.equal(0, throttle)
    assert.are.equal(-1, roll)
  end)

  it('carries a run of inputs with consecutive sequence numbers', function()
    local inputs = {}
    for index = 1, 6 do
      inputs[index] = { seq = 100 + index, throttle = 0, roll = 0, pitch = 0, yaw = 0 }
    end
    local message = protocol.decode(protocol.input(7, inputs, 3, 6))
    assert.are.equal(7, message.ack_tick)
    assert.are.same({ 103, 104, 105, 106 }, {
      message.inputs[1].seq, message.inputs[2].seq, message.inputs[3].seq, message.inputs[4].seq,
    })
  end)

  it('round-trips a snapshot and the mode state', function()
    local delta = { tick = 40, base_tick = 38, changed = {}, removed = { 4 } }
    local message = protocol.decode(protocol.snapshot(17, delta))
    assert.are.equal(17, message.ack_seq)
    assert.are.same(delta, message.delta)

    local bytes = require 'src.util.bytes'
    local state = { phase = 'racing', pilots = { [2] = { lap = 1 } } }
    assert.are.same(state, protocol.decode(protocol.state(bytes.encode_value(state))).state)
    assert.is_function(replication.read)
  end)

  it('rejects unknown, truncated and padded packets', function()
    assert.has_error(function() protocol.decode('') end)
    assert.has_error(function() protocol.decode('\99') end)
    local hello = protocol.hello('ann', 'quad5')
    assert.has_error(function() protocol.decode(hello:sub(1, #hello - 2)) end)
    assert.has_error(function() protocol.decode(hello .. 'x') end)
  end)
end)

local assist = require 'src.sim.assist'
local body = require 'src.sim.body'
local flight = require 'src.sim.flight'
local quat = require 'src.util.quat'

local GRAVITY, AIR = 9.81, 1.225
local DT = 1 / 120

local function near(expected, actual, tolerance)
  assert.is_true(math.abs(expected - actual) <= tolerance,
    ('expected %s within %s, got %s'):format(expected, tolerance, actual))
end

local function tilt_of(state)
  local _, up_y = quat.rotate(state.qx, state.qy, state.qz, state.qw, 0, 1, 0)
  return math.acos(math.max(-1, math.min(1, up_y)))
end

describe('assist', function()
  local tuning = assist.prepare('data.input.assist', require 'data.input.assist')

  -- Flies a vehicle under assist for `seconds`, with fixed commands.
  local function fly(kind, state, seconds, forward, right, climb, turn, payload)
    local params = flight.prepare(kind, require('data.kinds.' .. kind))
    local input = { throttle = 0, roll = 0, pitch = 0, yaw = 0 }
    local steepest = 0
    for _ = 1, math.floor(seconds / DT) do
      input.throttle, input.roll, input.pitch, input.yaw = assist.sticks(
        tuning, state, params, payload or 0, GRAVITY, forward, right, climb, turn)
      flight.step(state, params, input, DT, payload or 0, GRAVITY, AIR)
      steepest = math.max(steepest, tilt_of(state))
    end
    return steepest
  end

  describe('prepare', function()
    it('rejects missing, non-positive and impossible settings', function()
      local function broken(field, value)
        local settings = {}
        for key, original in pairs(require 'data.input.assist') do settings[key] = original end
        settings[field] = value
        return function() assist.prepare('test', settings) end
      end
      assert.has_error(broken('max_speed', nil))
      assert.has_error(broken('climb_gain', 0))
      assert.has_error(broken('max_tilt', 90))
    end)
  end)

  for _, kind in ipairs({ 'quad5', 'avata2', 'ten_inch' }) do
    describe('flying the ' .. kind, function()
      it('holds a hover with no commands', function()
        local state = body.new()
        state.py = 10
        fly(kind, state, 5, 0, 0, 0, 0)
        near(10, state.py, 0.5)
        near(0, state.vy, 0.05)
        near(0, math.sqrt(state.vx ^ 2 + state.vz ^ 2), 0.05)
        near(0, tilt_of(state), math.rad(1))
      end)

      it('flies forward at the speed limit without exceeding the tilt limit', function()
        local state = body.new()
        state.py = 10
        local steepest = fly(kind, state, 8, 1, 0, 0, 0)
        near(-tuning.max_speed, state.vz, tuning.max_speed * 0.15)
        near(0, state.vx, 0.1)
        near(0, state.vy, 0.3)
        assert.is_true(steepest <= tuning.max_tilt + math.rad(4))
      end)

      it('stops when the keys are released', function()
        local state = body.new()
        state.py = 10
        fly(kind, state, 5, 1, 0, 0, 0)
        fly(kind, state, 5, 0, 0, 0, 0)
        near(0, math.sqrt(state.vx ^ 2 + state.vz ^ 2), 0.3)
      end)

      it('slides right, climbs and descends on command', function()
        local state = body.new()
        state.py = 50
        fly(kind, state, 6, 0, 1, 0, 0)
        assert.is_true(state.vx > tuning.max_speed * 0.8)

        state = body.new()
        state.py = 50
        fly(kind, state, 4, 0, 0, 1, 0)
        near(tuning.max_climb, state.vy, 0.4)
        fly(kind, state, 4, 0, 0, -1, 0)
        near(-tuning.max_climb, state.vy, 0.4)
      end)

      it('turns right at the configured rate while staying level', function()
        local state = body.new()
        state.py = 10
        fly(kind, state, 2, 0, 0, 0, 1)
        near(-tuning.turn_rate, state.wy, tuning.turn_rate * 0.05)
        near(0, tilt_of(state), math.rad(2))
      end)

      it('rights itself from a steep bank', function()
        local state = body.new()
        state.py = 60
        state.qx, state.qy, state.qz, state.qw = quat.from_axis_angle(math.rad(100), 0, 0, 1)
        fly(kind, state, 4, 0, 0, 0, 0)
        near(0, tilt_of(state), math.rad(3))
        near(0, state.vy, 0.5)
      end)
    end)
  end

  it('moves along the nose, whichever way the vehicle faces', function()
    local state = body.new()
    state.py = 10
    state.qx, state.qy, state.qz, state.qw = quat.from_yaw(math.pi / 2)
    fly('quad5', state, 6, 1, 0, 0, 0)
    assert.is_true(state.vx < -tuning.max_speed * 0.8)
    near(0, state.vz, 0.2)
  end)

  it('still holds height with a payload aboard', function()
    local state = body.new()
    state.py = 10
    fly('quad5', state, 5, 0, 0, 0, 0, 0.25)
    near(0, state.vy, 0.05)
    near(10, state.py, 0.6)
  end)

  it('only ever asks for stick positions a pilot could give', function()
    local params = flight.prepare('quad5', require 'data.kinds.quad5')
    local state = body.new()
    state.vx, state.vy, state.vz = 40, -30, 25
    state.qx, state.qy, state.qz, state.qw = quat.from_axis_angle(2.5, 1, 0, 0)
    local throttle, roll, pitch, yaw = assist.sticks(tuning, state, params, 0, GRAVITY, 5, -5, 5, -5)
    assert.is_true(throttle >= 0 and throttle <= 1)
    for _, stick in ipairs({ roll, pitch, yaw }) do
      assert.is_true(stick >= -1 and stick <= 1)
    end
  end)
end)

describe('flight inverses', function()
  local params = flight.prepare('quad5', require 'data.kinds.quad5')

  it('stick_for_rate inverts stick_rate and saturates', function()
    for step = -10, 10 do
      local stick = step / 10
      near(stick, flight.stick_for_rate(flight.stick_rate(stick, params.roll), params.roll), 1e-5)
    end
    assert.are.equal(1, flight.stick_for_rate(1e6, params.roll))
    assert.are.equal(-1, flight.stick_for_rate(-1e6, params.roll))
  end)

  it('level_for_thrust inverts static thrust and saturates', function()
    for step = 0, 10 do
      local level = step / 10
      near(level, flight.level_for_thrust(params, flight.thrust(params, level, 0), 0), 1e-6)
    end
    assert.are.equal(0, flight.level_for_thrust(params, -5, 0))
    assert.are.equal(1, flight.level_for_thrust(params, 1e6, 0))
  end)

  it('level_for_thrust asks for more when air is flowing through the rotors', function()
    local force = params.mass * 9.81
    local still = flight.level_for_thrust(params, force, 0)
    local climbing = flight.level_for_thrust(params, force, 6)
    assert.is_true(climbing > still)
    near(force, flight.thrust(params, climbing, 6), 1e-4)
  end)
end)

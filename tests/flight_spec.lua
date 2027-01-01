local body = require 'src.sim.body'
local flight = require 'src.sim.flight'
local quat = require 'src.util.quat'

local GRAVITY, AIR = 9.81, 1.225
local DT = 1 / 120

local function definition()
  return {
    mass = 0.5,
    max_thrust = 20,
    thrust_curve = 0.5,
    pitch_speed = 60,
    motor_time_constant = 0.04,
    rate_time_constant = 0.03,
    linear_drag = 0.03,
    drag_area = { x = 0.01, y = 0.02, z = 0.006 },
    rates = {
      roll = { center = 200, max = 700, expo = 0.4 },
      pitch = { center = 200, max = 700, expo = 0.4 },
      yaw = { center = 150, max = 500, expo = 0.3 },
    },
  }
end

local function input(throttle, roll, pitch, yaw)
  return { throttle = throttle or 0, roll = roll or 0, pitch = pitch or 0, yaw = yaw or 0 }
end

local function fly(state, params, sticks, steps)
  for _ = 1, steps do
    flight.step(state, params, sticks, DT, 0, GRAVITY, AIR)
  end
end

local function near(expected, actual, tolerance)
  assert.is_true(math.abs(expected - actual) <= tolerance,
    ('expected %s within %s, got %s'):format(expected, tolerance, actual))
end

describe('flight', function()
  local params

  before_each(function()
    params = flight.prepare('test', definition())
  end)

  describe('prepare', function()
    local function broken(change)
      local def = definition()
      change(def)
      return function() flight.prepare('test', def) end
    end

    it('rejects physically meaningless definitions', function()
      assert.has_error(broken(function(def) def.mass = 0 end))
      assert.has_error(broken(function(def) def.max_thrust = -1 end))
      assert.has_error(broken(function(def) def.motor_time_constant = 0 end))
      assert.has_error(broken(function(def) def.pitch_speed = 0 end))
      assert.has_error(broken(function(def) def.thrust_curve = 1.5 end))
      assert.has_error(broken(function(def) def.rates.roll.max = 100 end))
      assert.has_error(broken(function(def) def.rates.yaw.expo = 2 end))
      assert.has_error(broken(function(def) def.drag_area.y = nil end))
      assert.has_error(broken(function(def) def.rates = nil end))
    end)

    it('converts rates to radians', function()
      near(math.rad(700), params.roll.max, 1e-12)
      near(math.rad(150), params.yaw.center, 1e-12)
    end)
  end)

  describe('stick_rate', function()
    it('is zero at centre and the maximum rate at full deflection', function()
      assert.are.equal(0, flight.stick_rate(0, params.roll))
      near(params.roll.max, flight.stick_rate(1, params.roll), 1e-12)
      near(-params.roll.max, flight.stick_rate(-1, params.roll), 1e-12)
    end)

    it('has the centre sensitivity as its slope near zero', function()
      near(params.roll.center, flight.stick_rate(0.001, params.roll) / 0.001, params.roll.center * 0.01)
    end)

    it('is odd, monotonic and clamps out-of-range sticks', function()
      local previous = -math.huge
      for step = -10, 10 do
        local x = step / 10
        local rate = flight.stick_rate(x, params.pitch)
        assert.is_true(rate > previous)
        near(-rate, flight.stick_rate(-x, params.pitch), 1e-12)
        previous = rate
      end
      assert.are.equal(flight.stick_rate(1, params.pitch), flight.stick_rate(4, params.pitch))
    end)
  end)

  describe('thrust', function()
    it('runs from zero to the maximum static thrust', function()
      assert.are.equal(0, flight.thrust(params, 0, 0))
      near(20, flight.thrust(params, 1, 0), 1e-12)
      near(20 * 0.5 * (0.5 * 0.5 + 0.5), flight.thrust(params, 0.5, 0), 1e-12)
    end)

    it('fades with air flowing through the rotors and dies at pitch speed', function()
      near(10, flight.thrust(params, 1, 30), 1e-12)
      assert.are.equal(0, flight.thrust(params, 1, 60))
      assert.are.equal(0, flight.thrust(params, 1, 90))
      assert.are.equal(0, flight.thrust(params, 0.5, 30))
      near(20, flight.thrust(params, 1, -15), 1e-12)
    end)
  end)

  describe('step', function()
    it('free-falls with the motors off, slowed only by drag', function()
      local state = body.new()
      fly(state, params, input(0), 120)
      assert.is_true(state.vy < -8 and state.vy > -GRAVITY)
      assert.are.equal(0, state.vx)
      assert.are.equal(0, state.vz)
    end)

    it('holds a hover when thrust equals weight', function()
      local level
      local low, high = 0, 1
      for _ = 1, 50 do
        level = (low + high) / 2
        if flight.thrust(params, level, 0) < params.mass * GRAVITY then low = level else high = level end
      end
      local state = body.new()
      state.thrust = level
      fly(state, params, input(level), 240)
      near(0, state.vy, 1e-3)
      near(0, state.py, 1e-2)
    end)

    it('spools the motors up with the configured time constant', function()
      local state = body.new()
      fly(state, params, input(1), math.floor(params.motor_time_constant / DT + 0.5))
      near(1 - math.exp(-1), state.thrust, 0.05)
      fly(state, params, input(1), 240)
      near(1, state.thrust, 1e-6)
    end)

    it('settles on the commanded rate on each axis with the right sign', function()
      local state = body.new()
      fly(state, params, input(0, 1, 0, 0), 120)
      near(-params.roll.max, state.wz, 1e-6)

      state = body.new()
      fly(state, params, input(0, 0, 1, 0), 120)
      near(-params.pitch.max, state.wx, 1e-6)

      state = body.new()
      fly(state, params, input(0, 0, 0, 1), 120)
      near(-params.yaw.max, state.wy, 1e-6)
    end)

    it('banks right and accelerates right when rolled right under power', function()
      local state = body.new()
      fly(state, params, input(0.6, 0.3, 0, 0), 30)
      local up_x = quat.rotate(state.qx, state.qy, state.qz, state.qw, 0, 1, 0)
      assert.is_true(up_x > 0)
      assert.is_true(state.vx > 0)
    end)

    it('flies forward (toward -Z) when pitched nose down under power', function()
      local state = body.new()
      fly(state, params, input(0.6, 0, 0.3, 0), 30)
      assert.is_true(state.vz < 0)
    end)

    it('turns the nose right with right yaw', function()
      local state = body.new()
      fly(state, params, input(0.4, 0, 0, 0.5), 30)
      local forward_x = quat.rotate(state.qx, state.qy, state.qz, state.qw, 0, 0, -1)
      assert.is_true(forward_x > 0)
    end)

    it('keeps the orientation a unit quaternion through aggressive manoeuvres', function()
      local state = body.new()
      fly(state, params, input(1, 1, -1, 1), 1200)
      local q = state
      near(1, math.sqrt(q.qx ^ 2 + q.qy ^ 2 + q.qz ^ 2 + q.qw ^ 2), 1e-9)
    end)

    it('climbs slower with a payload', function()
      local empty, loaded = body.new(), body.new()
      for _ = 1, 120 do
        flight.step(empty, params, input(1), DT, 0, GRAVITY, AIR)
        flight.step(loaded, params, input(1), DT, 0.3, GRAVITY, AIR)
      end
      assert.is_true(loaded.vy < empty.vy)
      assert.is_true(loaded.vy > 0)
    end)

    it('reaches a terminal speed instead of accelerating forever', function()
      local state = body.new()
      fly(state, params, input(1), 2400)
      local settled = state.vy
      fly(state, params, input(1), 240)
      near(settled, state.vy, 1e-3)
      assert.is_true(settled < params.pitch_speed)
    end)

    it('drags harder broadside than nose-on', function()
      local function coast(vx, vz)
        local state = body.new()
        state.vx, state.vz = vx, vz
        flight.step(state, params, input(0), DT, 0, 0, AIR)
        return math.sqrt(state.vx ^ 2 + state.vz ^ 2)
      end
      assert.is_true(coast(20, 0) < coast(0, -20))
    end)

    it('clamps out-of-range throttle', function()
      local state = body.new()
      fly(state, params, input(7), 600)
      near(1, state.thrust, 1e-6)
      fly(state, params, input(-3), 600)
      near(0, state.thrust, 1e-6)
    end)

    it('is deterministic: the same inputs give bit-identical states', function()
      local a, b = body.new(), body.new()
      for step = 1, 600 do
        local sticks = input(0.5 + 0.4 * math.sin(step * 0.01), math.sin(step * 0.05), math.cos(step * 0.03), 0.2)
        flight.step(a, params, sticks, DT, 0, GRAVITY, AIR)
        flight.step(b, params, sticks, DT, 0, GRAVITY, AIR)
      end
      assert.is_true(body.equal(a, b))
    end)
  end)
end)

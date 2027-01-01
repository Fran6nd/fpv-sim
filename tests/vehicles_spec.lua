-- Checks the shipped vehicle data against the figures their manufacturers
-- publish, by flying the flight model to its limits.

local flight = require 'src.sim.flight'
local performance = require 'src.sim.performance'
local world = require 'src.sim.world'
local settings = require 'tests.support.settings'

local GRAVITY, AIR = 9.81, 1.225

local function params_of(kind)
  return flight.prepare('data.kinds.' .. kind, require('data.kinds.' .. kind))
end

local function within(expected, actual, fraction)
  assert.is_true(math.abs(actual - expected) <= expected * fraction,
    ('expected %.2f within %d%%, got %.2f'):format(expected, fraction * 100, actual))
end

describe('vehicle data', function()
  for _, kind in ipairs({ 'quad5', 'avata2', 'ten_inch' }) do
    describe(kind, function()
      it('loads as a world kind with a camera mount and a model', function()
        local w = world.new(settings.with().world)
        local loaded = world.kind(w, kind)
        assert.is_table(loaded.params)
        assert.is_number(loaded.def.camera.forward)
        assert.is_number(loaded.def.camera.up)
        assert.are.equal('assets/models/' .. kind .. '.glb', loaded.def.model)
        local file = assert(io.open(loaded.def.model, 'rb'), 'model file is missing')
        assert.are.equal('glTF', file:read(4))
        file:close()
      end)

      it('hovers with throttle to spare and climbs at full throttle', function()
        local params = params_of(kind)
        local hover = performance.hover_level(params, GRAVITY)
        assert.is_true(hover > 0.1 and hover < 0.7, ('hover level %.2f'):format(hover))
        assert.is_true(performance.climb_rate(params, GRAVITY, AIR) > 5)
      end)

      it('reaches its configured roll rate', function()
        local params = params_of(kind)
        within(params.roll.max, performance.max_roll_rate(params, GRAVITY, AIR), 0.001)
      end)
    end)
  end

  describe('DJI Avata 2', function()
    it('weighs the published 377 g', function()
      assert.are.equal(0.377, require('data.kinds.avata2').mass)
    end)

    it('tops out at the published 27 m/s of Manual mode', function()
      within(27, performance.top_speed(params_of('avata2'), GRAVITY, AIR), 0.03)
    end)

    it('can out-climb the 9 m/s that Sport mode allows', function()
      assert.is_true(performance.climb_rate(params_of('avata2'), GRAVITY, AIR) >= 9)
    end)
  end)

  describe('10-inch long range', function()
    it('weighs the published 1912 g', function()
      assert.are.equal(1.912, require('data.kinds.ten_inch').mass)
    end)

    it('tops out at the published 140 km/h', function()
      within(140 / 3.6, performance.top_speed(params_of('ten_inch'), GRAVITY, AIR), 0.03)
    end)

    it('answers the sticks slower than the 5-inch', function()
      local ten, five = params_of('ten_inch'), params_of('quad5')
      assert.is_true(ten.rate_time_constant > five.rate_time_constant)
      assert.is_true(ten.motor_time_constant > five.motor_time_constant)
      assert.is_true(ten.roll.max < five.roll.max)
    end)
  end)

  describe('performance', function()
    it('refuses a vehicle that cannot lift itself', function()
      local def = require('data.kinds.quad5')
      local weak = {}
      for key, value in pairs(def) do weak[key] = value end
      weak.max_thrust = 1
      assert.has_error(function()
        performance.hover_level(flight.prepare('weak', weak), GRAVITY)
      end)
    end)
  end)
end)

local sticks = require 'src.util.sticks'

local function near(expected, actual)
  assert.is_true(math.abs(expected - actual) < 1e-9, ('expected %s, got %s'):format(expected, actual))
end

describe('sticks', function()
  it('zeroes readings inside the dead zone and rescales outside it', function()
    near(0, sticks.centered(0.01, 0.02, false))
    near(0, sticks.centered(-0.02, 0.02, false))
    near(1, sticks.centered(1, 0.02, false))
    near(-1, sticks.centered(-1, 0.02, false))
    near(0.5, sticks.centered(0.6, 0.2, false))
  end)

  it('inverts and clamps centred axes', function()
    near(-1, sticks.centered(1, 0, true))
    near(1, sticks.centered(3, 0, false))
  end)

  it('maps a throttle axis onto zero to one', function()
    near(0, sticks.throttle(-1, false))
    near(0.5, sticks.throttle(0, false))
    near(1, sticks.throttle(1, false))
    near(1, sticks.throttle(-1, true))
    near(1, sticks.throttle(5, false))
  end)

  it('turns opposing keys into a deflection', function()
    near(0, sticks.from_keys(false, false, 0.6))
    near(-0.6, sticks.from_keys(true, false, 0.6))
    near(0.6, sticks.from_keys(false, true, 0.6))
    near(0, sticks.from_keys(true, true, 0.6))
  end)

  it('ramps the keyboard throttle, holds it, and stops at the ends', function()
    near(0.5, sticks.ramp_throttle(0, false, true, 1, 0.5))
    near(0.5, sticks.ramp_throttle(0.5, false, false, 1, 0.5))
    near(0.25, sticks.ramp_throttle(0.5, true, false, 1, 0.25))
    near(1, sticks.ramp_throttle(0.9, false, true, 1, 1))
    near(0, sticks.ramp_throttle(0.1, true, false, 1, 1))
  end)
end)

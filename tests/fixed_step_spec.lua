local fixed_step = require 'src.util.fixed_step'

describe('fixed_step', function()
  it('turns elapsed time into whole steps and keeps the remainder', function()
    local stepper = fixed_step.new(100, 10)
    assert.are.equal(0, stepper:advance(0.004))
    assert.are.equal(1, stepper:advance(0.007))
    assert.are.equal(3, stepper:advance(0.030))
    assert.is_true(math.abs(stepper:alpha() - 0.1) < 1e-9)
    assert.is_true(math.abs(stepper:time_to_next() - 0.009) < 1e-9)
  end)

  it('yields the same step count however the time is sliced', function()
    local coarse, fine = fixed_step.new(120, 1000), fixed_step.new(120, 1000)
    local coarse_steps, fine_steps = 0, 0
    for _ = 1, 30 do coarse_steps = coarse_steps + coarse:advance(1 / 30) end
    for _ = 1, 240 do fine_steps = fine_steps + fine:advance(1 / 240) end
    assert.is_true(math.abs(coarse_steps - 120) <= 1)
    assert.is_true(math.abs(fine_steps - 120) <= 1)
  end)

  it('caps the steps after a stall and drops the backlog', function()
    local stepper = fixed_step.new(100, 5)
    assert.are.equal(5, stepper:advance(2))
    assert.are.equal(0, stepper:advance(0.001))
  end)

  it('rejects nonsensical rates and caps', function()
    assert.has_error(function() fixed_step.new(0, 5) end)
    assert.has_error(function() fixed_step.new(-60, 5) end)
    assert.has_error(function() fixed_step.new(60, 0) end)
    assert.has_error(function() fixed_step.new('fast', 5) end)
  end)
end)

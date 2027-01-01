-- Fixed-timestep accumulator. Converts variable frame time into a whole number of
-- simulation steps so game logic never depends on frame rate.

local fixed_step = {}

local Stepper = {}
Stepper.__index = Stepper

-- rate: steps per second. max_steps: cap per advance() so one long frame cannot
-- trigger an ever-growing catch-up loop; the surplus time is dropped.
function fixed_step.new(rate, max_steps)
  if type(rate) ~= 'number' or rate <= 0 then
    error(('fixed_step: rate must be a positive number, got %s'):format(tostring(rate)), 2)
  end
  if type(max_steps) ~= 'number' or max_steps < 1 then
    error(('fixed_step: max_steps must be >= 1, got %s'):format(tostring(max_steps)), 2)
  end
  return setmetatable({
    dt = 1 / rate,
    max_steps = max_steps,
    accumulator = 0,
  }, Stepper)
end

-- Adds elapsed time and returns how many fixed steps are now due.
function Stepper:advance(elapsed)
  self.accumulator = self.accumulator + elapsed
  local steps = math.floor(self.accumulator / self.dt)
  if steps > self.max_steps then
    steps = self.max_steps
    self.accumulator = 0
  else
    self.accumulator = self.accumulator - steps * self.dt
  end
  return steps
end

-- Seconds until the next step is due; lets a headless loop sleep instead of spin.
function Stepper:time_to_next()
  return self.dt - self.accumulator
end

-- Fraction of a step already accumulated, for render interpolation.
function Stepper:alpha()
  return self.accumulator / self.dt
end

return fixed_step

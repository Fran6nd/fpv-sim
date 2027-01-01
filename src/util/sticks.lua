-- Stick shaping shared by the input devices: pure functions from raw readings
-- to the normalized stick values the simulation takes.

local sticks = {}

local function clamp(x, low, high)
  if x < low then return low end
  if x > high then return high end
  return x
end

sticks.clamp = clamp

-- Centred axis reading [-1, 1] -> stick value with a dead zone around centre,
-- rescaled so travel stays continuous from the dead zone edge to full deflection.
function sticks.centered(raw, deadband, invert)
  local x = clamp(invert and -raw or raw, -1, 1)
  local magnitude = math.abs(x)
  if magnitude <= deadband then
    return 0
  end
  local scaled = (magnitude - deadband) / (1 - deadband)
  return x < 0 and -scaled or scaled
end

-- Throttle axis reading [-1, 1] -> throttle [0, 1].
function sticks.throttle(raw, invert)
  local x = clamp(invert and -raw or raw, -1, 1)
  return (x + 1) * 0.5
end

-- Two opposing keys -> -deflection, 0 or +deflection.
function sticks.from_keys(negative_down, positive_down, deflection)
  local value = 0
  if negative_down then value = value - deflection end
  if positive_down then value = value + deflection end
  return value
end

-- Virtual throttle stick moved by two keys; stays where it is left.
function sticks.ramp_throttle(current, down_held, up_held, rate, elapsed)
  local direction = sticks.from_keys(down_held, up_held, 1)
  return clamp(current + direction * rate * elapsed, 0, 1)
end

return sticks

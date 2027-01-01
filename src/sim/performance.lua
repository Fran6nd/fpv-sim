-- Steady-state performance figures of a vehicle, measured by flying the flight
-- model itself. Used to check vehicle data against published specifications
-- (top speed, climb rate) rather than trusting the numbers by eye.

local body = require 'src.sim.body'
local flight = require 'src.sim.flight'
local quat = require 'src.util.quat'

local performance = {}

local STEP = 1 / 120
local SETTLE_STEPS = 3600         -- 30 s of flight, enough to reach steady speed
local SEARCH_ITERATIONS = 40

local NEUTRAL = { throttle = 0, roll = 0, pitch = 0, yaw = 0 }
local FULL = { throttle = 1, roll = 0, pitch = 0, yaw = 0 }

-- Lowest motor level that holds the vehicle's weight in still air.
function performance.hover_level(params, gravity)
  local weight = params.mass * gravity
  if flight.thrust(params, 1, 0) < weight then
    error('performance: vehicle cannot lift its own weight', 2)
  end
  local low, high = 0, 1
  for _ = 1, SEARCH_ITERATIONS do
    local middle = (low + high) * 0.5
    if flight.thrust(params, middle, 0) < weight then
      low = middle
    else
      high = middle
    end
  end
  return high
end

-- Steady vertical speed at full throttle, level attitude.
function performance.climb_rate(params, gravity, air_density)
  local state = body.new()
  for _ = 1, SETTLE_STEPS do
    flight.step(state, params, FULL, STEP, 0, gravity, air_density)
  end
  return state.vy
end

-- Flies at full throttle with the nose held down by `tilt` radians and the
-- altitude held constant. Returns the steady forward speed and whether full
-- throttle at that tilt can in fact hold altitude.
local function cruise(params, gravity, air_density, tilt)
  local state = body.new()
  local qx, qy, qz, qw = quat.from_axis_angle(-tilt, 1, 0, 0)
  state.thrust = 1
  for _ = 1, SETTLE_STEPS do
    state.qx, state.qy, state.qz, state.qw = qx, qy, qz, qw
    state.vy = 0
    flight.step(state, params, FULL, STEP, 0, gravity, air_density)
  end
  local holds_altitude = state.vy >= 0
  return -state.vz, holds_altitude
end

-- Highest speed the vehicle sustains in level flight: the steepest tilt at
-- which full throttle still carries the weight.
function performance.top_speed(params, gravity, air_density)
  local low, high = 0, math.pi / 2
  for _ = 1, SEARCH_ITERATIONS do
    local middle = (low + high) * 0.5
    local _, holds_altitude = cruise(params, gravity, air_density, middle)
    if holds_altitude then
      low = middle
    else
      high = middle
    end
  end
  local speed = cruise(params, gravity, air_density, low)
  return speed, low
end

-- Steady roll rate in rad/s with the roll stick fully right.
function performance.max_roll_rate(params, gravity, air_density)
  local state = body.new()
  local input = { throttle = NEUTRAL.throttle, roll = 1, pitch = 0, yaw = 0 }
  for _ = 1, SETTLE_STEPS do
    flight.step(state, params, input, STEP, 0, gravity, air_density)
  end
  return -state.wz
end

return performance

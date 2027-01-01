-- Quadcopter flight dynamics in acro (rate) mode.
--
-- Attitude: sticks command body angular rates through a rate curve; the
-- airframe follows the commanded rate with a first-order lag standing in for
-- the flight controller loop.
--
-- Propulsion: throttle sets the motor level through a first-order lag. Static
-- thrust follows the motor level through a curve between linear and quadratic.
-- Thrust falls off as air flows through the rotors along the thrust axis,
-- reaching zero at the propellers' pitch speed, which is what caps top speed.
--
-- Drag: quadratic, with a separate drag area per body axis (a quad seen from
-- above is far larger than seen from the front), plus a linear term for rotor
-- drag.
--
-- Pure numbers, no allocation per step, no engine dependencies.

local config = require 'src.util.config'
local quat = require 'src.util.quat'

local flight = {}

local exp, sqrt, abs, rad = math.exp, math.sqrt, math.abs, math.rad

local RATE_SCHEMA = { center = 'number', max = 'number', expo = 'number' }

local SCHEMA = {
  mass = 'number',
  max_thrust = 'number',
  motor_time_constant = 'number',
  rate_time_constant = 'number',
  thrust_curve = 'number',
  pitch_speed = 'number',
  linear_drag = 'number',
  drag_area = { x = 'number', y = 'number', z = 'number' },
  rates = { roll = RATE_SCHEMA, pitch = RATE_SCHEMA, yaw = RATE_SCHEMA },
}

local function require_positive(source, def, field)
  if def[field] <= 0 then
    error(("config %s: '%s' must be > 0, got %s"):format(source, field, tostring(def[field])), 0)
  end
end

local function prepare_rate(source, name, rate)
  if rate.max < rate.center or rate.center < 0 then
    error(("config %s: rates.%s needs 0 <= center <= max"):format(source, name), 0)
  end
  if rate.expo < 0 or rate.expo > 1 then
    error(("config %s: rates.%s.expo must be within [0, 1]"):format(source, name), 0)
  end
  return { center = rad(rate.center), max = rad(rate.max), expo = rate.expo }
end

-- Validates a vehicle definition (rates in degrees per second, as pilots quote
-- them) and returns the parameter table used by step().
function flight.prepare(source, def)
  config.validate(source, def, SCHEMA)
  require_positive(source, def, 'mass')
  require_positive(source, def, 'max_thrust')
  require_positive(source, def, 'motor_time_constant')
  require_positive(source, def, 'rate_time_constant')
  require_positive(source, def, 'pitch_speed')
  if def.thrust_curve < 0 or def.thrust_curve > 1 then
    error(("config %s: 'thrust_curve' must be within [0, 1]"):format(source), 0)
  end
  return {
    mass = def.mass,
    max_thrust = def.max_thrust,
    motor_time_constant = def.motor_time_constant,
    rate_time_constant = def.rate_time_constant,
    thrust_curve = def.thrust_curve,
    pitch_speed = def.pitch_speed,
    linear_drag = def.linear_drag,
    drag_x = def.drag_area.x,
    drag_y = def.drag_area.y,
    drag_z = def.drag_area.z,
    roll = prepare_rate(source, 'roll', def.rates.roll),
    pitch = prepare_rate(source, 'pitch', def.rates.pitch),
    yaw = prepare_rate(source, 'yaw', def.rates.yaw),
  }
end

local function clamp(x, low, high)
  if x < low then return low end
  if x > high then return high end
  return x
end

-- Stick deflection [-1, 1] -> commanded rate in rad/s. Linear `center`
-- sensitivity around the middle, blending up to `max` at full deflection; expo
-- moves that extra rate toward the end of the stick travel.
function flight.stick_rate(deflection, rate)
  local x = clamp(deflection, -1, 1)
  local x5 = x * x * x * x * x
  local shaped = abs(x) * (x5 * rate.expo + x * (1 - rate.expo))
  return x * rate.center + (rate.max - rate.center) * shaped
end

-- Inverse of stick_rate: the stick deflection that commands `target` rad/s,
-- saturating at full deflection. Solved by bisection, as the curve is monotonic.
function flight.stick_for_rate(target, rate)
  if target >= rate.max then return 1 end
  if target <= -rate.max then return -1 end
  local low, high = -1, 1
  for _ = 1, 24 do
    local middle = (low + high) * 0.5
    if flight.stick_rate(middle, rate) < target then
      low = middle
    else
      high = middle
    end
  end
  return (low + high) * 0.5
end

-- Thrust in newtons for a motor level [0, 1] with air moving through the
-- rotors at `inflow` m/s along the thrust axis (0 or less means none).
function flight.thrust(params, level, inflow)
  local curve = params.thrust_curve
  local static = params.max_thrust * level * (curve * level + 1 - curve)
  if inflow <= 0 then
    return static
  end
  local reach = params.pitch_speed * level
  if inflow >= reach then
    return 0
  end
  return static * (1 - inflow / reach)
end

-- Inverse of thrust: the motor level [0, 1] that produces `force` newtons with
-- air moving through the rotors at `inflow` m/s, saturating at the ends.
-- Solved by bisection, as thrust rises monotonically with the motor level.
function flight.level_for_thrust(params, force, inflow)
  if force <= 0 then return 0 end
  if force >= flight.thrust(params, 1, inflow) then return 1 end
  local low, high = 0, 1
  for _ = 1, 24 do
    local middle = (low + high) * 0.5
    if flight.thrust(params, middle, inflow) < force then
      low = middle
    else
      high = middle
    end
  end
  return (low + high) * 0.5
end

-- Advances one body by dt seconds.
--   state        body table (see sim/body.lua), mutated in place
--   params       table from flight.prepare
--   input        { throttle = [0,1], roll, pitch, yaw = [-1,1] }
--                roll +1 = right, pitch +1 = nose down, yaw +1 = right
--   payload      extra carried mass in kg
--   gravity      downward acceleration in m/s^2
--   air_density  kg/m^3
function flight.step(state, params, input, dt, payload, gravity, air_density)
  local motor_blend = 1 - exp(-dt / params.motor_time_constant)
  local throttle = clamp(input.throttle, 0, 1)
  state.thrust = state.thrust + (throttle - state.thrust) * motor_blend

  local rate_blend = 1 - exp(-dt / params.rate_time_constant)
  local target_wx = -flight.stick_rate(input.pitch, params.pitch)
  local target_wy = -flight.stick_rate(input.yaw, params.yaw)
  local target_wz = -flight.stick_rate(input.roll, params.roll)
  local wx = state.wx + (target_wx - state.wx) * rate_blend
  local wy = state.wy + (target_wy - state.wy) * rate_blend
  local wz = state.wz + (target_wz - state.wz) * rate_blend
  state.wx, state.wy, state.wz = wx, wy, wz

  local qx, qy, qz, qw = quat.integrate(state.qx, state.qy, state.qz, state.qw, wx, wy, wz, dt)
  state.qx, state.qy, state.qz, state.qw = qx, qy, qz, qw

  -- Forces are worked out in the body frame, where thrust is along +Y and each
  -- axis has its own drag area, then turned back into the world frame.
  local vx, vy, vz = state.vx, state.vy, state.vz
  local bx, by, bz = quat.rotate(-qx, -qy, -qz, qw, vx, vy, vz)
  local pressure = 0.5 * air_density * sqrt(vx * vx + vy * vy + vz * vz)
  local linear = params.linear_drag
  local force_x = -(pressure * params.drag_x + linear) * bx
  local force_y = -(pressure * params.drag_y + linear) * by + flight.thrust(params, state.thrust, by)
  local force_z = -(pressure * params.drag_z + linear) * bz
  local wfx, wfy, wfz = quat.rotate(qx, qy, qz, qw, force_x, force_y, force_z)

  local inverse_mass = 1 / (params.mass + payload)
  vx = vx + wfx * inverse_mass * dt
  vy = vy + (wfy * inverse_mass - gravity) * dt
  vz = vz + wfz * inverse_mass * dt
  state.vx, state.vy, state.vz = vx, vy, vz

  state.px = state.px + vx * dt
  state.py = state.py + vy * dt
  state.pz = state.pz + vz * dt
end

return flight

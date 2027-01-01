-- Assisted flight: turns simple "go this way" commands into the stick inputs an
-- acro pilot would give. The vehicle levels itself, holds its height, and
-- stops when the commands are released.
--
-- It works like a flight controller's self-levelling mode sitting in front of
-- the normal flight model: it reads the vehicle's state and answers with
-- throttle, roll, pitch and yaw stick positions, so the simulation and the
-- network protocol see ordinary stick input.
--
-- Commands, each in [-1, 1]: forward, right, climb, turn (positive = right).

local config = require 'src.util.config'
local flight = require 'src.sim.flight'
local quat = require 'src.util.quat'

local assist = {}

local sqrt, sin, rad = math.sqrt, math.sin, math.rad

local SCHEMA = {
  max_speed = 'number',
  max_tilt = 'number',
  max_climb = 'number',
  turn_rate = 'number',
  speed_gain = 'number',
  attitude_gain = 'number',
  climb_gain = 'number',
}

-- Below this much of the thrust pointing up, height control stops asking for
-- more throttle to compensate: the vehicle is on its side or inverted and
-- needs to right itself first.
local MIN_UPRIGHT = 0.3
-- Horizontal length of the forward axis below which the heading is undefined
-- (nose pointing straight up or down).
local MIN_HEADING = 1e-3

local function clamp(x, low, high)
  if x < low then return low end
  if x > high then return high end
  return x
end

-- Validates assist settings (angles in degrees, as in data/input/assist.lua)
-- and returns the table sticks() takes.
function assist.prepare(source, settings)
  config.validate(source, settings, SCHEMA)
  for field in pairs(SCHEMA) do
    if settings[field] <= 0 then
      error(("config %s: '%s' must be > 0"):format(source, field), 0)
    end
  end
  if settings.max_tilt >= 90 then
    error(("config %s: 'max_tilt' must be below 90 degrees"):format(source), 0)
  end
  return {
    max_speed = settings.max_speed,
    max_tilt = rad(settings.max_tilt),
    max_climb = settings.max_climb,
    turn_rate = rad(settings.turn_rate),
    speed_gain = settings.speed_gain,
    attitude_gain = settings.attitude_gain,
    climb_gain = settings.climb_gain,
  }
end

-- Stick positions that carry out the commands for a vehicle in the given state.
--   tuning   table from assist.prepare
--   state    the vehicle's body (see sim/body.lua)
--   params   the vehicle's flight parameters (from flight.prepare)
--   payload  carried mass in kg
--   gravity  m/s^2
-- Returns throttle, roll, pitch, yaw.
function assist.sticks(tuning, state, params, payload, gravity, forward, right, climb, turn)
  local qx, qy, qz, qw = state.qx, state.qy, state.qz, state.qw

  -- Heading frame: the vehicle's forward and right directions flattened onto
  -- the ground, so "forward" means along the nose whatever the current tilt.
  local fx, _, fz = quat.rotate(qx, qy, qz, qw, 0, 0, -1)
  local flat = sqrt(fx * fx + fz * fz)
  local forward_speed, right_speed = 0, 0
  if flat > MIN_HEADING then
    fx, fz = fx / flat, fz / flat
    forward_speed = state.vx * fx + state.vz * fz
    right_speed = state.vx * -fz + state.vz * fx
  end

  -- Speed error -> lean angle, limited to the maximum tilt.
  local max_tilt = tuning.max_tilt
  local lean_forward = clamp(
    tuning.speed_gain * (clamp(forward, -1, 1) * tuning.max_speed - forward_speed), -max_tilt, max_tilt)
  local lean_right = clamp(
    tuning.speed_gain * (clamp(right, -1, 1) * tuning.max_speed - right_speed), -max_tilt, max_tilt)

  -- Attitude: compare where world-up is in the body frame with where it would
  -- be at the wanted lean, and command body rates that close the gap.
  local up_x, up_y, up_z = quat.rotate(-qx, -qy, -qz, qw, 0, 1, 0)
  local want_x, want_z = -sin(lean_right), sin(lean_forward)
  local want_y = sqrt(1 - clamp(want_x * want_x + want_z * want_z, 0, 1))
  local gain = tuning.attitude_gain
  local rate_x = gain * (want_y * up_z - want_z * up_y)
  local rate_z = gain * (want_x * up_y - want_y * up_x)
  local rate_y = -clamp(turn, -1, 1) * tuning.turn_rate

  -- Height: hold the wanted vertical speed, adding thrust for the tilt.
  local wanted_climb = clamp(climb, -1, 1) * tuning.max_climb
  local acceleration = gravity + tuning.climb_gain * (wanted_climb - state.vy)
  local upright = up_y > MIN_UPRIGHT and up_y or MIN_UPRIGHT
  local force = (params.mass + payload) * acceleration / upright
  local _, inflow = quat.rotate(-qx, -qy, -qz, qw, state.vx, state.vy, state.vz)
  local throttle = flight.level_for_thrust(params, force, inflow)

  return throttle,
         -flight.stick_for_rate(rate_z, params.roll),
         -flight.stick_for_rate(rate_x, params.pitch),
         -flight.stick_for_rate(rate_y, params.yaw)
end

return assist

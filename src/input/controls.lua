-- Pilot input for the client: a USB radio when one is connected, the keyboard
-- otherwise. Produces the four stick values the simulation takes.
--
-- The keyboard flies in one of two ways: 'simple' (direction keys, the vehicle
-- levels itself and holds its height; see sim/assist.lua) or 'acro' (the keys
-- move the sticks directly). A radio always flies acro.

local assist = require 'src.sim.assist'
local config = require 'src.util.config'
local joystick = require 'src.bridge.joystick'
local log = require 'src.util.log'
local sticks = require 'src.util.sticks'

local controls = {}

local KEYBOARD_SCHEMA = {
  throttle_up = 'string', throttle_down = 'string',
  yaw_left = 'string', yaw_right = 'string',
  pitch_forward = 'string', pitch_back = 'string',
  roll_left = 'string', roll_right = 'string',
  throttle_rate = 'number',
  deflection = 'number',
}

local AXIS_SCHEMA = { axis = 'number', invert = 'boolean' }

local RADIO_SCHEMA = {
  roll = AXIS_SCHEMA, pitch = AXIS_SCHEMA, throttle = AXIS_SCHEMA, yaw = AXIS_SCHEMA,
  deadband = 'number',
}

local ASSIST_KEYS_SCHEMA = {
  forward = 'string', back = 'string', left = 'string', right = 'string',
  turn_left = 'string', turn_right = 'string', up = 'string', down = 'string',
}

-- Seconds between checks for a radio being plugged in or removed.
local RESCAN_INTERVAL = 1

local Controls = {}
Controls.__index = Controls

function controls.new()
  if not joystick.available() then
    log.warn('joystick library not reachable; flying with the keyboard only')
  end
  local assist_settings = config.load('data.input.assist', { keys = ASSIST_KEYS_SCHEMA })
  return setmetatable({
    assist_keys = assist_settings.keys,
    assist_tuning = assist.prepare('data.input.assist', assist_settings),
    keyboard = config.load('data.input.keyboard', KEYBOARD_SCHEMA),
    radio = config.load('data.input.radio', RADIO_SCHEMA),
    radio_id = nil,
    axes = {},
    since_scan = RESCAN_INTERVAL,
    throttle = 0,
    roll = 0,
    pitch = 0,
    yaw = 0,
  }, Controls)
end

local function rescan(self)
  local id, name = joystick.find()
  if id ~= self.radio_id then
    if id then
      log.info("radio connected: '%s'", name)
    else
      log.info('radio disconnected; using the keyboard')
    end
    self.radio_id = id
  end
end

local function read_radio(self)
  local map = self.radio
  local count = joystick.read_axes(self.radio_id, self.axes)
  local highest = math.max(map.roll.axis, map.pitch.axis, map.throttle.axis, map.yaw.axis)
  if count < highest then
    return false
  end
  local axes = self.axes
  self.throttle = sticks.throttle(axes[map.throttle.axis], map.throttle.invert)
  self.roll = sticks.centered(axes[map.roll.axis], map.deadband, map.roll.invert)
  self.pitch = sticks.centered(axes[map.pitch.axis], map.deadband, map.pitch.invert)
  self.yaw = sticks.centered(axes[map.yaw.axis], map.deadband, map.yaw.invert)
  return true
end

local function read_keyboard(self, elapsed)
  local keys = self.keyboard
  local down = lovr.system.isKeyDown
  self.throttle = sticks.ramp_throttle(self.throttle,
    down(keys.throttle_down), down(keys.throttle_up), keys.throttle_rate, elapsed)
  self.roll = sticks.from_keys(down(keys.roll_left), down(keys.roll_right), keys.deflection)
  self.pitch = sticks.from_keys(down(keys.pitch_back), down(keys.pitch_forward), keys.deflection)
  self.yaw = sticks.from_keys(down(keys.yaw_left), down(keys.yaw_right), keys.deflection)
end

local function read_simple(self, vehicle, gravity)
  local keys = self.assist_keys
  local down = lovr.system.isKeyDown
  self.throttle, self.roll, self.pitch, self.yaw = assist.sticks(
    self.assist_tuning, vehicle.body, vehicle.params, vehicle.payload, gravity,
    sticks.from_keys(down(keys.back), down(keys.forward), 1),
    sticks.from_keys(down(keys.left), down(keys.right), 1),
    sticks.from_keys(down(keys.down), down(keys.up), 1),
    sticks.from_keys(down(keys.turn_left), down(keys.turn_right), 1))
end

local function hold_simple(self, vehicle, gravity)
  self.throttle, self.roll, self.pitch, self.yaw = assist.sticks(
    self.assist_tuning, vehicle.body, vehicle.params, vehicle.payload, gravity, 0, 0, 0, 0)
end

-- Samples the input devices.
--   flying    false while a menu is open, so menu keys never steer the vehicle:
--             simple mode hovers in place, acro centres the sticks and holds
--             the throttle
--   simple    keyboard mode: true for assisted flight, false for acro
--   vehicle   the entity being flown, or nil; assisted flight needs its state
--   gravity   the world's gravity, for assisted flight
function Controls:update(elapsed, flying, simple, vehicle, gravity)
  self.since_scan = self.since_scan + elapsed
  if self.since_scan >= RESCAN_INTERVAL then
    self.since_scan = 0
    rescan(self)
  end

  if self.radio_id and read_radio(self) then
    return
  end
  if simple then
    if not vehicle then
      self.throttle, self.roll, self.pitch, self.yaw = 0, 0, 0, 0
    elseif flying then
      read_simple(self, vehicle, gravity)
    else
      hold_simple(self, vehicle, gravity)
    end
  elseif flying then
    read_keyboard(self, elapsed)
  else
    self.roll, self.pitch, self.yaw = 0, 0, 0
  end
end

return controls

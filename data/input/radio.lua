-- Radio transmitter connected as a USB joystick. Axis numbers start at 1 and
-- follow the channel order the radio exposes (AETR by default).

return {
  roll     = { axis = 1, invert = false },
  pitch    = { axis = 2, invert = false },
  throttle = { axis = 3, invert = false },
  yaw      = { axis = 4, invert = false },

  deadband = 0.02,        -- stick travel around centre treated as zero
}

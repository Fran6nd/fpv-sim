-- Keyboard flying. Throttle keys move a virtual throttle stick that stays
-- where it is left, like the real one; the other axes spring back to centre.

return {
  throttle_up = 'w',
  throttle_down = 's',
  yaw_left = 'a',
  yaw_right = 'd',
  pitch_forward = 'up',
  pitch_back = 'down',
  roll_left = 'left',
  roll_right = 'right',

  throttle_rate = 1.0,    -- full stick travels per second while a throttle key is held
  deflection = 0.6,       -- stick position a held direction key commands
}

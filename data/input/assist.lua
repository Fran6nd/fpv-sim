-- Simple keyboard flying: self-levelling, height-holding flight driven by
-- direction keys. Limits are close to a camera drone's beginner mode.

return {
  keys = {
    forward = 'w',
    back = 's',
    left = 'a',
    right = 'd',
    turn_left = 'q',
    turn_right = 'e',
    up = 'space',
    down = 'lshift',
  },

  max_speed = 8,          -- m/s over the ground with a direction key held
  max_tilt = 30,          -- degrees, steepest lean used to get there
  max_climb = 4,          -- m/s up or down
  turn_rate = 120,        -- degrees per second

  speed_gain = 0.12,      -- radians of lean per m/s of speed error
  attitude_gain = 8,      -- 1/s, how hard the attitude is pulled to the target
  climb_gain = 4,         -- 1/s, how hard vertical speed is pulled to the target
}

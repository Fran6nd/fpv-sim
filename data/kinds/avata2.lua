-- DJI Avata 2 in Manual (acro) mode.
--
-- From DJI's published specifications:
--   takeoff weight 377 g; top speed 27 m/s in Manual mode; airframe
--   185 x 212 x 64 mm; 3032S three-blade props, 75.66 mm across.
-- Not published, estimated here:
--   max_thrust   from an independent review's measured thrust-to-weight ratio
--                of 3.39 (dronexl.co, April 2024); the test altitude was high,
--                so sea-level thrust may be somewhat greater
--   drag_area    y fitted so the model tops out at the published 27 m/s;
--                x and z from the airframe's outline
--   rates, time constants, thrust_curve, pitch_speed: typical for the class
-- tests/vehicles_spec.lua checks the published figures against the model.

return {
  dynamics = 'quad',
  visual = 'quad',
  arm_reach = 0.062,              -- m, centre to motor along each body axis
  rotor_radius = 0.0378,           -- m

  collision_radius = 0.12,        -- m
  crash_speed = 8,                -- m/s; the prop guards shrug off light hits

  mass = 0.377,                   -- kg (published)
  max_thrust = 12.5,              -- N static, all four motors (measured ratio)
  thrust_curve = 0.6,
  pitch_speed = 50,               -- m/s
  motor_time_constant = 0.05,     -- s
  rate_time_constant = 0.045,     -- s

  linear_drag = 0.02,             -- N per m/s
  drag_area = { x = 0.012, y = 0.014, z = 0.008 },

  rates = {
    roll  = { center = 150, max = 600, expo = 0.40 },
    pitch = { center = 150, max = 600, expo = 0.40 },
    yaw   = { center = 120, max = 450, expo = 0.30 },
  },

  camera = {
    forward = 0.07,
    up = 0.01,
  },
}

-- 10-inch long-range quadcopter on 6S, modelled on the iFlight Helion 10.
--
-- From the manufacturer's listing:
--   takeoff weight about 1912 g with a 6S 8000 mAh pack; top speed 140 km/h;
--   3110 900KV motors with 10x5 three-blade props.
-- From motor vendors' bench charts for this motor class with that prop:
--   roughly 3.4 to 4.5 kg of static thrust per motor; the low end is used, as
--   bench figures are taken at full voltage with no sag.
-- Not published, estimated here:
--   drag_area    y fitted so the model tops out at the published 140 km/h;
--                x and z from the airframe's outline
--   rates and time constants: a large, heavy-propped quad answers slower
-- tests/vehicles_spec.lua checks the published figures against the model.

return {
  dynamics = 'quad',
  visual = 'quad',
  arm_reach = 0.148,              -- m, centre to motor along each body axis
  rotor_radius = 0.127,           -- m

  collision_radius = 0.3,         -- m
  crash_speed = 6,                -- m/s

  mass = 1.912,                   -- kg (published, with battery)
  max_thrust = 135,               -- N static, all four motors (bench data)
  thrust_curve = 0.6,
  pitch_speed = 56,               -- m/s
  motor_time_constant = 0.09,     -- s
  rate_time_constant = 0.07,      -- s

  linear_drag = 0.08,             -- N per m/s
  drag_area = { x = 0.030, y = 0.066, z = 0.022 },

  rates = {
    roll  = { center = 120, max = 420, expo = 0.35 },
    pitch = { center = 120, max = 420, expo = 0.35 },
    yaw   = { center = 100, max = 300, expo = 0.25 },
  },

  camera = {
    forward = 0.16,
    up = 0.04,
  },
}

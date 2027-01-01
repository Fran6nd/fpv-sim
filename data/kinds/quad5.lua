-- 5-inch freestyle quadcopter on 6S: a typical build, not one specific product.
-- No published performance figures to match; values are representative of the
-- class (about 150 km/h flat out, hover near a third of the throttle).

return {
  dynamics = 'quad',
  visual = 'quad',
  arm_reach = 0.08,               -- m, centre to motor along each body axis
  rotor_radius = 0.0635,          -- m

  collision_radius = 0.18,        -- m
  crash_speed = 7,                -- m/s of ground impact that counts as a crash

  mass = 0.65,                    -- kg, with battery
  max_thrust = 34,                -- N static, all four motors
  thrust_curve = 0.6,             -- 0 = thrust linear in motor level, 1 = quadratic
  pitch_speed = 80,               -- m/s, airflow at which the props stop pulling
  motor_time_constant = 0.045,    -- s, throttle to thrust
  rate_time_constant = 0.035,     -- s, stick to angular rate

  linear_drag = 0.03,             -- N per m/s
  -- Drag area (drag coefficient x area, m^2) seen along each body axis:
  -- x = from the side, y = from above, z = from the front.
  drag_area = { x = 0.010, y = 0.018, z = 0.006 },

  -- Degrees per second. `center` is the sensitivity around mid-stick, `max` the
  -- rate at full deflection, `expo` how late the extra rate comes in.
  rates = {
    roll  = { center = 180, max = 720, expo = 0.45 },
    pitch = { center = 180, max = 720, expo = 0.45 },
    yaw   = { center = 150, max = 540, expo = 0.30 },
  },

  -- FPV camera position, relative to the airframe.
  camera = {
    forward = 0.08,               -- m ahead of the centre
    up = 0.03,                    -- m above the centre
  },
}

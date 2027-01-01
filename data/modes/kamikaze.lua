-- Kamikaze mode: fly a single-use drone into a target and detonate its payload.
-- Everything inside the blast radius is destroyed; closer targets score more.
-- The drone is spent on every run and each pilot gets a limited number of them.
-- "PG-7" is only a flavour label for the payload; the blast is a game value in
-- metres, nothing more.

return {
  -- Vehicles pilots may fly here; the first is the default.
  vehicles = { 'quad5', 'avata2', 'ten_inch' },

  target_kind = 'target',   -- the destructible kind placed for each target
  payload = 'PG-7',         -- payload label shown on the HUD (flavour only)
  payload_mass = 0.5,       -- kg of payload the drone carries, added to its mass
  blast_radius = 6,         -- m; targets within this of the detonation are destroyed
  contact_radius = 1.2,     -- m; flying this close to a target detonates the drone
  drones = 5,               -- attempts: drones the pilot gets before the round is lost
  base_points = 100,        -- points for a destroyed target, before the proximity bonus
  time_limit = 180,         -- s before the round ends on its own

  -- Launch pad: x, y, z in metres, yaw in degrees (0 faces -Z, positive turns left).
  spawns = {
    { x = -1.5, y = 0.3, z = 10, yaw = 0 },
    { x =  1.5, y = 0.3, z = 10, yaw = 0 },
    { x = -1.5, y = 0.3, z = 13, yaw = 0 },
    { x =  1.5, y = 0.3, z = 13, yaw = 0 },
  },

  -- Targets to destroy. x, z in metres; the mode rests each one on the ground.
  targets = {
    { x =   0, z = -16 },
    { x = -13, z = -26 },
    { x =  13, z = -30 },
    { x =  -5, z = -44 },
    { x =  18, z = -18 },
  },
}

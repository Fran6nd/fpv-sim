-- Delivery mode: pick the parcel up at a pad, set it down in the drop zone.

return {
  -- Vehicles pilots may fly here; the first is the default.
  vehicles = { 'quad5', 'avata2', 'ten_inch' },
  parcel = 'parcel',
  parcel_mass = 0.25,     -- kg added to the carrier
  carry_offset = 0.22,    -- m the parcel hangs below the carrier

  pickup_radius = 1.0,    -- m from the parcel to grab it
  handling_speed = 2.5,   -- m/s, fastest a pilot may fly to grab or drop
  drop_radius = 1.5,      -- m, horizontal size of a drop zone
  drop_height = 1.2,      -- m above ground, highest a drop counts from

  target = 5,             -- deliveries that win the round
  time_limit = 240,       -- s

  spawns = {
    { x = -1.5, y = 0.2, z = 4, yaw = 0 },
    { x =  1.5, y = 0.2, z = 4, yaw = 0 },
    { x = -1.5, y = 0.2, z = 7, yaw = 0 },
    { x =  1.5, y = 0.2, z = 7, yaw = 0 },
  },

  -- Orders cycle through the pads and drop zones in order.
  pads = {
    { x =   0, z = -10 },
    { x =  18, z = -22 },
    { x = -20, z = -16 },
  },
  drops = {
    { x = -14, z = -34 },
    { x =  10, z =  -4 },
    { x =  24, z = -40 },
    { x = -30, z =  -6 },
  },
}

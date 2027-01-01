-- Race mode: fly the gates in order for a number of laps.

return {
  -- Vehicles pilots may fly here; the first is the default.
  vehicles = { 'quad5', 'avata2', 'ten_inch' },
  laps = 3,
  countdown = 3,          -- s between the first pilot joining and the start
  finish_grace = 30,      -- s the others get to finish after the winner
  gate_radius = 1.6,      -- m, opening of a gate unless it sets its own

  -- Start grid: x, y, z in metres, yaw in degrees (0 faces -Z, positive turns left).
  spawns = {
    { x = -1.5, y = 0.2, z = 6, yaw = 0 },
    { x =  1.5, y = 0.2, z = 6, yaw = 0 },
    { x = -1.5, y = 0.2, z = 9, yaw = 0 },
    { x =  1.5, y = 0.2, z = 9, yaw = 0 },
  },

  -- Gates in flying order. yaw is the direction of travel through the gate.
  gates = {
    { x =   0, y = 2.0, z = -12, yaw =    0 },
    { x =  -8, y = 2.5, z = -30, yaw =   45 },
    { x = -26, y = 3.0, z = -38, yaw =   90 },
    { x = -40, y = 2.5, z = -24, yaw =  180 },
    { x = -34, y = 2.0, z =  -4, yaw = -135, radius = 2.0 },
    { x = -16, y = 2.0, z =   8, yaw =  -90 },
  },
}

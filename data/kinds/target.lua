-- Kamikaze target: a structure the kamikaze mode places and destroys. Like the
-- delivery parcel it is static, moved and removed only by the mode, never by
-- physics. It reuses the parcel model for its box shape; the mode draws a ring
-- around it so it reads as an objective.

return {
  dynamics = 'static',
  model = 'assets/models/parcel.glb',
  collision_radius = 0.6,         -- m, the target's size for the blast and contact
}

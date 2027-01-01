-- Voxel maps a flight can be moved onto, by name: the file and where it sits
-- in the world. A mode flies over the map its own data names (or the open
-- field); picking one of these replaces that, in the level picker or with
-- --map. The names match the .vxl files in assets/maps/.
--
-- Placement (see src/sim/terrain.lua): `voxel_size` is the edge of a voxel in
-- metres and `origin` the world position of the map's top corner (0, 0, 0).
-- Map x runs along world x, map y along world z, and map z points down.

return {
  -- Rolling hills around a flat field of obstacles: rings, arches and pillars.
  -- The field (map z 56) lies level with the flat ground, and the map is
  -- placed so that every spawn, gate, pad and drop zone of the shipped modes
  -- is on the field with at least 5 m to the nearest obstacle.
  hills = {
    file = 'assets/maps/hills.vxl',
    voxel_size = 1,
    origin = { x = -254, y = 56, z = -275 },
  },
}

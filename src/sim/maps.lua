-- Which voxel map a game flies over. A mode's data may name one (`map`); a
-- map picked by name from data/maps.lua replaces it. The server, offline play
-- and the predicting client all choose through here, so they load the same
-- terrain.

local config = require 'src.util.config'
local terrain = require 'src.sim.terrain'

local maps = {}

local REGISTRY = 'data.maps'

local function known_names(registry)
  local names = {}
  for name in pairs(registry) do
    names[#names + 1] = tostring(name)
  end
  table.sort(names)
  return table.concat(names, ', ')
end

-- The placement data/maps.lua gives the map `name`:
--   { file = 'assets/maps/<name>.vxl', voxel_size = metres, origin = { x, y, z } }
-- An unknown name is a configuration error.
function maps.config(name)
  if type(name) ~= 'string' or not name:match('^[%w_]+$') then
    error(("config %s: invalid map name '%s'"):format(REGISTRY, tostring(name)), 0)
  end
  local registry = config.load(REGISTRY)
  local map_config = registry[name]
  if map_config == nil then
    error(("config %s: no map named '%s' (it has: %s)"):format(REGISTRY, name, known_names(registry)), 0)
  end
  return map_config
end

-- Loads the terrain of a game of mode `mode_id`: the map picked by name when
-- `picked` is given, otherwise the one the mode's data names. Returns nil for
-- a mode with no map and none picked: it flies over the flat ground only.
function maps.terrain(mode_id, mode_config, picked)
  if picked ~= nil then
    return terrain.load(maps.config(picked), ('%s.%s'):format(REGISTRY, tostring(picked)))
  end
  if mode_config.map ~= nil then
    return terrain.load(mode_config.map, 'data.modes.' .. mode_id)
  end
  return nil
end

return maps

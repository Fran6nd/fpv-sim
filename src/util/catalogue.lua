-- What there is to pick from: the vehicles a pilot can fly, the game modes and
-- the voxel maps. Built from the data files, so a new kind or mode shows up in
-- the menus and in server announcements without any list to keep in step.
--
-- The labels come from the pilot options (data/options.lua), which is also
-- where a pick is remembered; a flyable kind, a mode or a map with no choice
-- there is an error, so forgetting to add one fails at startup rather than
-- hiding it.

local config = require 'src.util.config'
local flight = require 'src.sim.flight'
local performance = require 'src.sim.performance'

local catalogue = {}

local STATIC_DYNAMICS = 'static'
local MAP_EXTENSION = '%.vxl$'
local NO_MAP = 'open field'

local KIND_SCHEMA = { dynamics = 'string' }
local MODE_SCHEMA = { vehicles = 'table' }
local WORLD_SCHEMA = { gravity = 'number', air_density = 'number' }

local function module_names(file_names)
  local names = {}
  for _, file_name in ipairs(file_names) do
    local name = file_name:match('^([%w_]+)%.lua$')
    if name then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

-- The choice of option `key` whose `field` equals `value`.
local function choice_for(pilot_options, key, field, value, source)
  for _, choice in ipairs(pilot_options.by_key[key].choices) do
    if choice[field] == value then
      return choice
    end
  end
  error(("catalogue: %s has no choice under option '%s' in data/options.lua"):format(source, key), 0)
end

-- The flyable vehicles among the files of data/kinds/, by kind name.
--   file_names      the directory's entries, e.g. { 'quad5.lua', ... }
--   pilot_options   the pilot options (its 'vehicle' option names each kind)
--   world_settings  the `world` table of data/game.lua
-- Each entry: { kind, choice, label, mass (kg), top_speed (m/s), climb_rate
-- (m/s), hover (throttle fraction that holds a hover) }, the figures measured
-- from the flight model.
function catalogue.drones(file_names, pilot_options, world_settings)
  config.validate('game settings world', world_settings, WORLD_SCHEMA)
  local gravity, air_density = world_settings.gravity, world_settings.air_density
  local drones = {}
  for _, kind in ipairs(module_names(file_names)) do
    local source = 'data.kinds.' .. kind
    local def = config.load(source, KIND_SCHEMA)
    if def.dynamics ~= STATIC_DYNAMICS then
      local choice = choice_for(pilot_options, 'vehicle', 'kind', kind, source)
      local params = flight.prepare(source, def)
      drones[#drones + 1] = {
        kind = kind,
        choice = choice.id,
        label = choice.label,
        mass = params.mass,
        top_speed = performance.top_speed(params, gravity, air_density),
        climb_rate = performance.climb_rate(params, gravity, air_density),
        hover = performance.hover_level(params, gravity),
      }
    end
  end
  return drones
end

-- The name a mode's map goes by: its file name without directory and
-- extension, or 'open field' for a mode that flies over the flat ground.
function catalogue.map_name(mode_config)
  if mode_config.map == nil then
    return NO_MAP
  end
  if type(mode_config.map) ~= 'table' or type(mode_config.map.file) ~= 'string' then
    error("catalogue: a mode's 'map' must be a table naming a 'file'", 2)
  end
  return (mode_config.map.file:match('([^/]+)$'):gsub('%.[%w]+$', ''))
end

-- The game modes among the files of data/modes/. Each entry: { id, choice,
-- label, map (name, see map_name), vehicles (count of kinds allowed) }.
function catalogue.modes(file_names, pilot_options)
  local modes = {}
  for _, id in ipairs(module_names(file_names)) do
    local source = 'data.modes.' .. id
    local mode_config = config.load(source, MODE_SCHEMA)
    local choice = choice_for(pilot_options, 'mode', 'mode', id, source)
    modes[#modes + 1] = {
      id = id,
      choice = choice.id,
      label = choice.label,
      map = catalogue.map_name(mode_config),
      vehicles = #mode_config.vehicles,
    }
  end
  return modes
end

-- The voxel maps a pilot can pick among the files of assets/maps/. Each entry:
-- { name, file, choice, label }.
--   pilot_options   the pilot options (its 'map' option names each map)
--   placements      the table of data/maps.lua, which places each map
-- A map file with no choice or no placement is an error, and so is a choice
-- whose map file is missing: every map offered can be flown.
function catalogue.maps(file_names, directory, pilot_options, placements)
  local maps, installed = {}, {}
  for _, file_name in ipairs(file_names) do
    if file_name:match(MAP_EXTENSION) then
      local name = file_name:gsub(MAP_EXTENSION, '')
      local file = directory .. '/' .. file_name
      local choice = choice_for(pilot_options, 'map', 'map', name, ("map '%s'"):format(file))
      local placement = placements[name]
      if type(placement) ~= 'table' or placement.file ~= file then
        error(("catalogue: map '%s' needs an entry '%s' in data/maps.lua that names it as its file"):format(
          file, name), 0)
      end
      maps[#maps + 1] = { name = name, file = file, choice = choice.id, label = choice.label }
      installed[name] = true
    end
  end
  for _, choice in ipairs(pilot_options.by_key.map.choices) do
    if choice.map ~= nil and not installed[choice.map] then
      error(("catalogue: option 'map' in data/options.lua offers '%s', which is not in %s"):format(
        tostring(choice.map), directory), 0)
    end
  end
  table.sort(maps, function(a, b) return a.name < b.name end)
  return maps
end

return catalogue

local lfs = require 'lfs'

local catalogue = require 'src.util.catalogue'
local options = require 'src.util.options'
local settings = require 'tests.support.settings'

local function entries(directory)
  local names = {}
  for entry in lfs.dir(directory) do
    if entry:sub(1, 1) ~= '.' then
      names[#names + 1] = entry
    end
  end
  return names
end

local function pilot_options()
  return options.new(require 'data.options')
end

describe('catalogue', function()
  describe('drones', function()
    local drones = catalogue.drones(entries('data/kinds'), pilot_options(), settings.with().world)

    local function drone(kind)
      for _, entry in ipairs(drones) do
        if entry.kind == kind then
          return entry
        end
      end
      return nil
    end

    it('lists every flyable kind in data/kinds and nothing else', function()
      local kinds = {}
      for index, entry in ipairs(drones) do
        kinds[index] = entry.kind
      end
      assert.are.same({ 'avata2', 'quad5', 'ten_inch' }, kinds)
      assert.is_nil(drone('parcel'))
    end)

    it('names each drone by the pilot option that selects it', function()
      local chosen = pilot_options()
      for _, entry in ipairs(drones) do
        chosen:set('vehicle', entry.choice)
        assert.are.equal(entry.kind, chosen:choice('vehicle').kind)
        assert.are.equal(entry.label, chosen:choice('vehicle').label)
      end
    end)

    it('measures the figures from the flight model', function()
      local avata = drone('avata2')
      assert.are.equal(0.377, avata.mass)
      assert.is_true(math.abs(avata.top_speed - 27) < 1, ('top speed %.1f'):format(avata.top_speed))
      for _, entry in ipairs(drones) do
        assert.is_true(entry.top_speed > 20 and entry.top_speed < 80)
        assert.is_true(entry.climb_rate > 5)
        assert.is_true(entry.hover > 0.1 and entry.hover < 0.7)
      end
    end)

    it('fails loudly for a flyable kind the pilot options do not offer', function()
      local limited = options.new({
        { key = 'vehicle', label = 'Vehicle', default = 'quad5', choices = {
          { id = 'quad5', label = 'Quad', kind = 'quad5' },
        } },
      })
      local ok, problem = pcall(catalogue.drones, { 'quad5.lua', 'avata2.lua' }, limited, settings.with().world)
      assert.is_false(ok)
      assert.matches('data.kinds.avata2', problem, 1, true)
    end)
  end)

  describe('modes', function()
    it('lists every mode in data/modes with the map it flies on', function()
      local modes = catalogue.modes(entries('data/modes'), pilot_options())
      local ids = {}
      for index, mode in ipairs(modes) do
        ids[index] = mode.id
        assert.is_string(mode.label)
        assert.are.equal('open field', mode.map)
        assert.is_true(mode.vehicles >= 1)
      end
      assert.are.same({ 'delivery', 'kamikaze', 'race' }, ids)
    end)

    it('covers every mode script', function()
      local scripts = {}
      for _, entry in ipairs(entries('src/modes')) do
        if entry ~= 'init.lua' then
          scripts[#scripts + 1] = entry
        end
      end
      assert.are.equal(#scripts, #catalogue.modes(entries('data/modes'), pilot_options()))
    end)

    it('names a map after its file', function()
      assert.are.equal('hills', catalogue.map_name({ map = { file = 'assets/maps/hills.vxl' } }))
      assert.are.equal('open field', catalogue.map_name({}))
      assert.has_error(function() catalogue.map_name({ map = 'assets/maps/hills.vxl' }) end)
    end)
  end)

  describe('maps', function()
    local function map_options(names)
      local choices = { { id = 'mode', label = "The mode's own" } }
      for _, name in ipairs(names) do
        choices[#choices + 1] = { id = name, label = name:upper(), map = name }
      end
      return options.new({ { key = 'map', label = 'Map', default = 'mode', choices = choices } })
    end

    local function placements(names)
      local placed = {}
      for _, name in ipairs(names) do
        placed[name] = {
          file = ('assets/maps/%s.vxl'):format(name), voxel_size = 1, origin = { x = 0, y = 64, z = 0 },
        }
      end
      return placed
    end

    local function refuses(file_names, offered, placed, expected)
      local ok, problem = pcall(catalogue.maps, file_names, 'assets/maps', map_options(offered), placements(placed))
      assert.is_false(ok)
      assert.matches(expected, problem, 1, true)
    end

    it('lists the voxel maps in assets/maps, each offered to the pilot and placed', function()
      local maps = catalogue.maps(entries('assets/maps'), 'assets/maps', pilot_options(), require 'data.maps')
      assert.are.same({ { name = 'hills', file = 'assets/maps/hills.vxl', choice = 'hills', label = 'Hills' } }, maps)
    end)

    it('skips files that are not maps and sorts the rest', function()
      local names = { 'ridge', 'canyon' }
      local maps = catalogue.maps({ 'notes.txt', 'ridge.vxl', 'canyon.vxl' }, 'assets/maps',
        map_options(names), placements(names))
      assert.are.same({ 'canyon', 'ridge' }, { maps[1].name, maps[2].name })
      assert.are.same({ 'CANYON', 'RIDGE' }, { maps[1].label, maps[2].label })
    end)

    it('fails loudly for a map file the pilot options do not offer', function()
      refuses({ 'ridge.vxl', 'canyon.vxl' }, { 'ridge' }, { 'ridge', 'canyon' }, 'assets/maps/canyon.vxl')
    end)

    it('fails loudly for a map file data/maps.lua does not place', function()
      refuses({ 'ridge.vxl' }, { 'ridge' }, {}, "needs an entry 'ridge' in data/maps.lua")
    end)

    it('fails loudly for a placement that names another file', function()
      local placed = placements({ 'ridge' })
      placed.ridge.file = 'assets/maps/other.vxl'
      local ok, problem = pcall(catalogue.maps, { 'ridge.vxl' }, 'assets/maps', map_options({ 'ridge' }), placed)
      assert.is_false(ok)
      assert.matches('data/maps.lua', problem, 1, true)
    end)

    it('fails loudly for an offered map whose file is not installed', function()
      refuses({ 'ridge.vxl' }, { 'ridge', 'canyon' }, { 'ridge', 'canyon' }, "offers 'canyon'")
    end)
  end)
end)

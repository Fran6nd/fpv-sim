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
      assert.are.same({ 'delivery', 'race' }, ids)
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
    it('lists the voxel maps in assets/maps', function()
      local maps = catalogue.maps(entries('assets/maps'), 'assets/maps')
      assert.are.same({ { name = 'hills', file = 'assets/maps/hills.vxl' } }, maps)
    end)

    it('skips files that are not maps and sorts the rest', function()
      local maps = catalogue.maps({ 'notes.txt', 'ridge.vxl', 'canyon.vxl' }, 'assets/maps')
      assert.are.same({ 'canyon', 'ridge' }, { maps[1].name, maps[2].name })
    end)
  end)
end)

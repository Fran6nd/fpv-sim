-- VXL map parsing. The shipped map's expected figures are what the owner's
-- voxel toolkit reports for the same file; span handling is checked on maps
-- built byte by byte.

local files = require 'src.util.files'
local voxel_grid = require 'src.util.voxel_grid'
local voxels = require 'tests.support.voxels'
local vxl = require 'src.util.vxl'

local GREEN, RED, BLUE, GREY = 0x40a040, 0xff0000, 0x0000ff, 0x808080

describe('vxl parser', function()
  describe('on the shipped map', function()
    local map

    setup(function() map = vxl.parse(files.read('assets/maps/hills.vxl')) end)

    it('reads a 512 x 512 x 64 map', function()
      assert.are.same({ 512, 512, 64 }, { map.size_x, map.size_y, map.size_z })
    end)

    it('agrees with the voxel tool on how many voxels are solid and on the surface', function()
      assert.are.equal(6347126, voxel_grid.count_solid(map))
      assert.are.equal(592746, voxel_grid.count_surface(map))
      assert.are.equal(274583, map.color_count)
    end)

    it('agrees with the voxel tool on sampled voxels', function()
      -- An arch: lintel top and underside, air in the opening, ground below.
      assert.are.equal(0xe0a030, voxel_grid.color(map, 256, 222, 38))
      assert.are.equal(0xe0a030, voxel_grid.color(map, 256, 222, 41))
      assert.is_false(voxel_grid.solid(map, 256, 222, 42))
      assert.is_false(voxel_grid.solid(map, 256, 222, 55))
      assert.are.equal(0x548838, voxel_grid.color(map, 256, 222, 56))
      assert.is_true(voxel_grid.solid(map, 256, 222, 63))
      assert.is_nil(voxel_grid.color(map, 256, 222, 63))
      -- A tunnel under a hill: rock on top, buried voxels, the bore, its floor.
      assert.is_false(voxel_grid.solid(map, 100, 300, 35))
      assert.are.equal(0x7d7a74, voxel_grid.color(map, 100, 300, 36))
      assert.is_true(voxel_grid.solid(map, 100, 300, 38))
      assert.is_nil(voxel_grid.color(map, 100, 300, 38))
      assert.are.equal(0x6b4a2b, voxel_grid.color(map, 100, 300, 41))
      assert.is_false(voxel_grid.solid(map, 100, 300, 42))
      assert.is_false(voxel_grid.solid(map, 100, 300, 53))
      assert.are.equal(0x6b4a2b, voxel_grid.color(map, 100, 300, 54))
      assert.is_true(voxel_grid.solid(map, 100, 300, 63))
    end)

    it('has nothing above the highest voxel the tool reports', function()
      for y = 0, 511, 7 do
        for x = 0, 511, 7 do
          for z = 0, 7 do
            assert.is_false(voxel_grid.solid(map, x, y, z))
          end
        end
      end
      assert.is_true(voxel_grid.solid(map, 125, 120, 8))
    end)
  end)

  describe('spans', function()
    it('reads a flat map: air above the ground, solid below, colour on top', function()
      local map = vxl.parse(voxels.map_bytes(voxels.ground_column(50, GREEN)))
      assert.are.equal(512 * 512 * 14, voxel_grid.count_solid(map))
      assert.are.equal(512 * 512, map.color_count)
      assert.is_false(voxel_grid.solid(map, 0, 0, 49))
      assert.is_true(voxel_grid.solid(map, 0, 0, 50))
      assert.is_true(voxel_grid.solid(map, 511, 511, 63))
      assert.are.equal(GREEN, voxel_grid.color(map, 300, 17, 50))
      assert.is_nil(voxel_grid.color(map, 300, 17, 51))
    end)

    it('reads an overhang: a floating run with a coloured top and bottom', function()
      local column = voxels.column({
        { air = 0, start = 10, top = { RED, GREY }, bottom = { BLUE } },
        { air = 20, start = 30, top = { GREEN } },
      })
      local map = vxl.parse(voxels.map_bytes(voxels.ground_column(63, GREY), { { x = 7, y = 3, column = column } }))
      local solid = {}
      for z = 0, 63 do solid[z] = voxel_grid.solid(map, 7, 3, z) end
      for z = 0, 9 do assert.is_false(solid[z], 'z ' .. z) end
      for z = 10, 19 do assert.is_true(solid[z], 'z ' .. z) end
      for z = 20, 29 do assert.is_false(solid[z], 'z ' .. z) end
      for z = 30, 63 do assert.is_true(solid[z], 'z ' .. z) end
      assert.are.equal(RED, voxel_grid.color(map, 7, 3, 10))
      assert.are.equal(GREY, voxel_grid.color(map, 7, 3, 11))
      assert.is_nil(voxel_grid.color(map, 7, 3, 12))
      assert.is_nil(voxel_grid.color(map, 7, 3, 18))
      assert.are.equal(BLUE, voxel_grid.color(map, 7, 3, 19))
      assert.are.equal(GREEN, voxel_grid.color(map, 7, 3, 30))
      -- The neighbours are untouched: columns are stored y-outermost.
      assert.is_false(voxel_grid.solid(map, 3, 7, 30))
      assert.is_false(voxel_grid.solid(map, 8, 3, 30))
      assert.is_true(voxel_grid.solid(map, 8, 3, 63))
    end)

    it('reads runs that cross the 32-voxel word boundary', function()
      local column = voxels.column({
        { air = 0, start = 28, top = { RED }, bottom = { BLUE } },
        { air = 36, start = 40, top = { GREEN } },
      })
      local map = vxl.parse(voxels.map_bytes(voxels.ground_column(63, GREY), { { x = 0, y = 0, column = column } }))
      for z = 0, 63 do
        local expected = (z >= 28 and z <= 35) or z >= 40
        assert.are.equal(expected, voxel_grid.solid(map, 0, 0, z), 'z ' .. z)
      end
      assert.are.equal(BLUE, voxel_grid.color(map, 0, 0, 35))
    end)

    it('reads a column solid to the very top and one with no colour at all', function()
      local full = voxels.column({ { air = 0, start = 0, top = { RED } } })
      local bare = voxels.column({ { air = 0, start = 5, top = {} } })
      local map = vxl.parse(voxels.map_bytes(voxels.ground_column(63, GREY), {
        { x = 1, y = 0, column = full }, { x = 2, y = 0, column = bare },
      }))
      assert.is_true(voxel_grid.solid(map, 1, 0, 0))
      assert.are.equal(RED, voxel_grid.color(map, 1, 0, 0))
      assert.is_false(voxel_grid.solid(map, 2, 0, 4))
      assert.is_true(voxel_grid.solid(map, 2, 0, 5))
      assert.is_nil(voxel_grid.color(map, 2, 0, 5))
    end)
  end)

  describe('rejects', function()
    local flat = voxels.map_bytes(voxels.ground_column(60, GREY))

    local function rejects(data, expected)
      local ok, problem = pcall(vxl.parse, data)
      assert.is_false(ok, 'the parser accepted bad data')
      assert.is_truthy(tostring(problem):find(expected, 1, true),
        ("error '%s' does not mention '%s'"):format(tostring(problem), expected))
    end

    local function with_column(column)
      return voxels.map_bytes(voxels.ground_column(60, GREY), { { x = 9, y = 4, column = column } })
    end

    it('input that is not a string', function()
      assert.has_error(function() vxl.parse(nil) end)
    end)

    it('data far too short to be a map', function()
      rejects('', 'truncated')
      rejects(('\0'):rep(4096), 'truncated')
    end)

    it('a map cut off inside a column, naming the column', function()
      rejects(flat:sub(1, #flat - 3), 'column 511 511')
      rejects(flat:sub(1, #flat - 8), 'column 511 511')
    end)

    it('bytes after the last column', function()
      rejects(flat .. '\0\0\0\0', '4 unexpected bytes')
    end)

    it('a span whose colours do not fit the depth', function()
      rejects(with_column(string.char(0, 60, 64, 0) .. ('\0'):rep(20)), 'bad span in column 9 4')
      rejects(with_column(string.char(0, 60, 40, 0)), 'bad span in column 9 4')
    end)

    it('a span whose length cannot hold its colours', function()
      rejects(with_column(string.char(2, 10, 12, 0) .. ('\0'):rep(12) .. voxels.ground_column(60, GREY)),
        'cannot hold')
    end)

    it('a span that starts above the previous one', function()
      local column = voxels.column({
        { air = 0, start = 30, top = { RED } },
        { air = 20, start = 25, top = { GREEN } },
      })
      rejects(with_column(column), 'bad span in column 9 4')
    end)

    it('a span whose colours start above its own air', function()
      local column = voxels.column({
        { air = 0, start = 10, top = { RED } },
        { air = 30, start = 25, top = { GREEN } },
      })
      rejects(with_column(column), 'bad span in column 9 4')
    end)

    it('bottom voxels that overlap the span above them', function()
      local column = voxels.column({
        { air = 0, start = 10, top = { RED, RED, RED }, bottom = { BLUE, BLUE, BLUE } },
        { air = 14, start = 20, top = { GREEN } },
      })
      rejects(with_column(column), 'overlap')
    end)
  end)
end)

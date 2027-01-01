-- Mesh generation from voxel grids: only outer faces, merged where they can
-- be, wound outward, placed by the pivot or the map corner.

local files = require 'src.util.files'
local kv6 = require 'src.util.kv6'
local voxel_grid = require 'src.util.voxel_grid'
local voxel_mesh = require 'src.util.voxel_mesh'
local voxels = require 'tests.support.voxels'
local vxl = require 'src.util.vxl'

local EPSILON = 1e-5

local function vertex(mesh, index)
  local v = mesh.vertices[index]
  return { v.x, v.y, v.z }, { v.nx, v.ny, v.nz }, v.r * 65536 + v.g * 256 + v.b, v.a
end

local function sub(a, b) return { a[1] - b[1], a[2] - b[2], a[3] - b[3] } end
local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
local function cross(a, b)
  return { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] }
end

-- Each rectangle of the mesh: its area, normal, colour and corner positions.
local function quads(mesh)
  local list = {}
  for quad = 0, mesh.quad_count - 1 do
    local p0, normal, color = vertex(mesh, quad * 4)
    local p1 = vertex(mesh, quad * 4 + 1)
    local p2 = vertex(mesh, quad * 4 + 2)
    local p3 = vertex(mesh, quad * 4 + 3)
    local facing = cross(sub(p1, p0), sub(p3, p0))
    list[#list + 1] = {
      corners = { p0, p1, p2, p3 },
      normal = normal,
      color = color,
      area = math.sqrt(dot(facing, facing)),
      facing = facing,
    }
  end
  return list
end

local function total_area(mesh)
  local sum = 0
  for _, quad in ipairs(quads(mesh)) do sum = sum + quad.area end
  return sum
end

local function bounds(mesh)
  local low, high = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
  for index = 0, mesh.vertex_count - 1 do
    local position = vertex(mesh, index)
    for axis = 1, 3 do
      low[axis] = math.min(low[axis], position[axis])
      high[axis] = math.max(high[axis], position[axis])
    end
  end
  return low, high
end

-- Faces between a solid voxel of the box low..high and air, counted one by one.
local function exposed_faces(grid, low, high)
  local count = 0
  local solid = voxel_grid.solid
  for z = low[3], high[3] do
    for y = low[2], high[2] do
      for x = low[1], high[1] do
        if solid(grid, x, y, z) then
          if not solid(grid, x - 1, y, z) then count = count + 1 end
          if not solid(grid, x + 1, y, z) then count = count + 1 end
          if not solid(grid, x, y - 1, z) then count = count + 1 end
          if not solid(grid, x, y + 1, z) then count = count + 1 end
          if not solid(grid, x, y, z - 1) then count = count + 1 end
          if not solid(grid, x, y, z + 1) then count = count + 1 end
        end
      end
    end
  end
  return count
end

local function assert_well_formed(mesh)
  assert.are.equal(mesh.quad_count * 4, mesh.vertex_count)
  assert.are.equal(mesh.quad_count * 6, mesh.index_count)
  assert.are.equal(mesh.quad_count * 2, mesh.triangle_count)
  for index = 0, mesh.index_count - 1 do
    assert.is_true(mesh.indices[index] < mesh.vertex_count)
  end
  for number, quad in ipairs(quads(mesh)) do
    local normal = quad.normal
    assert.is_near(1, dot(normal, normal), EPSILON)
    -- Counter-clockwise seen from outside: the winding agrees with the normal.
    assert.is_true(dot(quad.facing, normal) > 0, 'quad ' .. number .. ' is wound inward')
    for triangle = 0, 1 do
      local at = (number - 1) * 6 + triangle * 3
      local a = vertex(mesh, mesh.indices[at])
      local b = vertex(mesh, mesh.indices[at + 1])
      local c = vertex(mesh, mesh.indices[at + 2])
      assert.is_true(dot(cross(sub(b, a), sub(c, a)), normal) > 0, 'a triangle is wound inward')
    end
  end
end

describe('voxel mesh', function()
  describe('from a model', function()
    it('turns a solid cube into its six outer faces', function()
      local mesh = voxel_mesh.from_model(kv6.parse(files.read('tests/fixtures/cube.kv6')), 0.1)
      assert.are.equal(6, mesh.quad_count)
      assert.are.equal(12, mesh.triangle_count)
      assert.are.equal(24, mesh.vertex_count)
      assert.are.equal(36, mesh.index_count)
      assert_well_formed(mesh)
      assert.is_near(6 * 0.4 * 0.4, total_area(mesh), EPSILON)
      for _, quad in ipairs(quads(mesh)) do
        assert.are.equal(0x336699, quad.color)
      end
      local _, _, _, alpha = vertex(mesh, 0)
      assert.are.equal(255, alpha)
    end)

    it('centres the mesh on the pivot', function()
      local low, high = bounds(voxel_mesh.from_model(kv6.parse(files.read('tests/fixtures/cube.kv6')), 0.1))
      for axis = 1, 3 do
        assert.is_near(-0.2, low[axis], EPSILON)
        assert.is_near(0.2, high[axis], EPSILON)
      end
    end)

    it('maps the model axes: x to x, y to z, z down', function()
      -- 2 wide, 3 long, 5 deep, pivot on the corner (0, 0, 0).
      local model = voxels.model_box(2, 3, 5, 0xffffff, { 0, 0, 0 })
      local low, high = bounds(voxel_mesh.from_model(model, 0.5))
      assert.are.same({ 0, -2.5, 0 }, low)
      assert.are.same({ 1, 0, 1.5 }, high)
    end)

    it('faces every side outward with the matching normal', function()
      local mesh = voxel_mesh.from_model(voxels.model_box(3, 3, 3, 0x102030), 1)
      local seen = {}
      for _, quad in ipairs(quads(mesh)) do
        local centre = { 0, 0, 0 }
        for _, corner in ipairs(quad.corners) do
          for axis = 1, 3 do centre[axis] = centre[axis] + corner[axis] / 4 end
        end
        assert.is_near(1.5, dot(centre, quad.normal), EPSILON)
        seen[('%d %d %d'):format(quad.normal[1], quad.normal[2], quad.normal[3])] = true
      end
      for _, key in ipairs({ '1 0 0', '-1 0 0', '0 1 0', '0 -1 0', '0 0 1', '0 0 -1' }) do
        assert.is_true(seen[key], 'no face towards ' .. key)
      end
    end)

    it('yields exactly the outer faces of an n-cube, whatever n', function()
      for size = 1, 6 do
        local mesh = voxel_mesh.from_model(voxels.model_box(size, size, size, 0x808080), 0.25)
        assert.are.equal(12, mesh.triangle_count)
        assert.is_near(6 * (size * 0.25) ^ 2, total_area(mesh), EPSILON)
      end
    end)

    it('never merges faces of different colours', function()
      local model = voxels.grid(4, 2, 2, function() return true end,
        function(x) return x < 2 and 0xff0000 or 0x00ff00 end)
      model.pivot_x, model.pivot_y, model.pivot_z = 0, 0, 0
      local mesh = voxel_mesh.from_model(model, 1)
      -- The two ends are one rectangle each; the four long sides split in two.
      assert.are.equal(10, mesh.quad_count)
      assert_well_formed(mesh)
      local area = { [0xff0000] = 0, [0x00ff00] = 0 }
      for _, quad in ipairs(quads(mesh)) do
        area[quad.color] = area[quad.color] + quad.area
        local colour_side = quad.color == 0xff0000
        for _, corner in ipairs(quad.corners) do
          assert.is_true(colour_side and corner[1] <= 2 or not colour_side and corner[1] >= 2)
        end
      end
      assert.is_near(20, area[0xff0000], EPSILON)
      assert.is_near(20, area[0x00ff00], EPSILON)
    end)

    it('covers every exposed face of a shape with holes, and nothing else', function()
      local model = kv6.parse(files.read('tests/fixtures/crate.kv6'))
      local mesh = voxel_mesh.from_model(model, 1)
      assert_well_formed(mesh)
      local faces = exposed_faces(model, { 0, 0, 0 }, { 5, 4, 3 })
      assert.is_near(faces, total_area(mesh), EPSILON)
      assert.is_true(mesh.quad_count < faces, 'no faces were merged')
      local colors = {}
      for _, quad in ipairs(quads(mesh)) do colors[quad.color] = true end
      assert.is_true(colors[0xff0000] and colors[0x0000ff] and colors[0x12ab34] and colors[0x8a5a2b])
    end)

    it('skips the faces a sealed interior would have', function()
      local model = kv6.parse(files.read('tests/fixtures/shell.kv6'))
      local mesh = voxel_mesh.from_model(model, 1)
      assert_well_formed(mesh)
      assert.is_near(exposed_faces(model, { 0, 0, 0 }, { 10, 10, 10 }), total_area(mesh), EPSILON)
    end)

    it('produces nothing for an empty model', function()
      local model = voxels.grid(3, 3, 3, function() return false end)
      model.pivot_x, model.pivot_y, model.pivot_z = 0, 0, 0
      local mesh = voxel_mesh.from_model(model, 1)
      assert.are.equal(0, mesh.quad_count)
      assert.are.equal('', voxel_mesh.vertex_data(mesh))
    end)

    it('grows its buffers for a model with many separate faces', function()
      local model = voxels.grid(12, 12, 12,
        function(x, y, z) return (x + y + z) % 2 == 0 end,
        function(x, y, z) return x * 65536 + y * 256 + z end)
      model.pivot_x, model.pivot_y, model.pivot_z = 6, 6, 6
      local mesh = voxel_mesh.from_model(model, 1)
      assert.are.equal(864 * 6, mesh.quad_count)
      assert_well_formed(mesh)
      local _, _, color = vertex(mesh, 0)
      assert.are.equal(0, color)
    end)

    it('hands out its buffers as strings of the documented size', function()
      local mesh = voxel_mesh.from_model(voxels.model_box(2, 2, 2, 0x010203), 1)
      assert.are.equal(28, voxel_mesh.VERTEX_BYTES)
      assert.are.equal(24 * 28, #voxel_mesh.vertex_data(mesh))
      assert.are.equal(36 * 4, #voxel_mesh.index_data(mesh))
      assert.are.same({
        { 'VertexPosition', 'vec3' }, { 'VertexNormal', 'vec3' }, { 'VertexColor', 'un8x4' },
      }, voxel_mesh.FORMAT)
    end)

    it('refuses bad arguments', function()
      local model = voxels.model_box(2, 2, 2, 0)
      assert.has_error(function() voxel_mesh.from_model(model, 0) end)
      assert.has_error(function() voxel_mesh.from_model(model, 'big') end)
      assert.has_error(function() voxel_mesh.from_model({}, 1) end)
      assert.has_error(function() voxel_mesh.from_model(voxels.grid(1, 1, 1, function() return true end), 1) end)
    end)
  end)

  describe('from a map', function()
    local GREEN = 0x40a040
    local flat, hills

    setup(function()
      flat = vxl.parse(voxels.map_bytes(voxels.ground_column(50, GREEN)))
      hills = vxl.parse(files.read('assets/maps/hills.vxl'))
    end)

    it('meshes an inner chunk of flat ground as its top and bottom only', function()
      local mesh = voxel_mesh.from_map(flat, 0.5, 32, 64, 63, 95)
      assert_well_formed(mesh)
      assert.are.equal(2, mesh.quad_count)
      local low, high = bounds(mesh)
      -- Map x 32..63 -> world x, map y 64..95 -> world z, map z 50..63 -> down.
      assert.are.same({ 16, -32, 32 }, low)
      assert.are.same({ 32, -25, 48 }, high)
      for _, quad in ipairs(quads(mesh)) do
        if quad.normal[2] > 0 then
          assert.are.equal(GREEN, quad.color)
          assert.are.equal(-25, quad.corners[1][2])
        else
          assert.are.equal(vxl.INTERIOR_COLOR, quad.color)
        end
      end
    end)

    it('closes the sides of a chunk on the edge of the map', function()
      local mesh = voxel_mesh.from_map(flat, 1, 0, 0, 31, 31)
      assert_well_formed(mesh)
      -- Top, bottom, and the two sides on the map's edge; the top row of each
      -- side is the coloured voxel, the rest has no colour of its own.
      assert.are.equal(6, mesh.quad_count)
      assert.is_near(2 * 32 * 32 + 2 * 32 * 14, total_area(mesh), EPSILON)
    end)

    it('covers exactly the exposed faces of a chunk of real terrain', function()
      for _, chunk in ipairs({ { 96, 96, 127, 127 }, { 240, 208, 271, 239 }, { 480, 0, 511, 31 } }) do
        local mesh = voxel_mesh.from_map(hills, 1, chunk[1], chunk[2], chunk[3], chunk[4])
        assert_well_formed(mesh)
        local faces = exposed_faces(hills, { chunk[1], chunk[2], 0 }, { chunk[3], chunk[4], 63 })
        assert.is_near(faces, total_area(mesh), 1e-3)
        assert.is_true(mesh.quad_count < faces)
      end
    end)

    it('uses the colours of the map', function()
      -- The arch at map 256, 222: its lintel's top face is at map z 38.
      local mesh = voxel_mesh.from_map(hills, 1, 247, 221, 265, 223)
      local found = false
      for _, quad in ipairs(quads(mesh)) do
        if quad.color == 0xe0a030 and quad.normal[2] > 0 and quad.corners[1][2] == -38 then
          found = true
        end
      end
      assert.is_true(found, 'the top of the arch is missing')
    end)

    it('is the same mesh every time', function()
      local a = voxel_mesh.from_map(hills, 0.5, 96, 96, 127, 127)
      local b = voxel_mesh.from_map(hills, 0.5, 96, 96, 127, 127)
      assert.are.equal(voxel_mesh.vertex_data(a), voxel_mesh.vertex_data(b))
      assert.are.equal(voxel_mesh.index_data(a), voxel_mesh.index_data(b))
    end)

    it('refuses chunks outside the map and bad arguments', function()
      assert.has_error(function() voxel_mesh.from_map(flat, 1, -1, 0, 31, 31) end)
      assert.has_error(function() voxel_mesh.from_map(flat, 1, 0, 0, 512, 31) end)
      assert.has_error(function() voxel_mesh.from_map(flat, 1, 40, 0, 31, 31) end)
      assert.has_error(function() voxel_mesh.from_map(flat, 1, 0.5, 0, 31, 31) end)
      assert.has_error(function() voxel_mesh.from_map(flat, 0, 0, 0, 31, 31) end)
      assert.has_error(function() voxel_mesh.from_map({}, 1, 0, 0, 31, 31) end)
    end)
  end)
end)

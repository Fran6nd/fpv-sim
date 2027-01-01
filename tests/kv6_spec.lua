-- KV6 parsing, checked against fixtures made with the owner's voxel toolkit.
-- The expected sizes, pivots, counts and colours are what that tool reports
-- for the same files.

local bytes = require 'src.util.bytes'
local files = require 'src.util.files'
local kv6 = require 'src.util.kv6'
local voxel_grid = require 'src.util.voxel_grid'

local function load(name)
  return kv6.parse(files.read('tests/fixtures/' .. name .. '.kv6'))
end

-- Builds a KV6 file from a size, a pivot and voxels listed in file order
-- ({ x, y, z, rgb }, x then y then z rising).
local function encode(size, pivot, list)
  local writer = bytes.writer():raw('Kvxl')
  writer:u32(size[1]):u32(size[2]):u32(size[3])
  writer:f32(pivot[1]):f32(pivot[2]):f32(pivot[3])
  writer:u32(#list)
  local slabs, columns = {}, {}
  for _, voxel in ipairs(list) do
    local x, y, z, rgb = voxel[1], voxel[2], voxel[3], voxel[4]
    writer:u8(rgb % 256):u8(math.floor(rgb / 256) % 256):u8(math.floor(rgb / 65536)):u8(0x80)
    writer:u16(z):u8(0x3f):u8(0)
    slabs[x] = (slabs[x] or 0) + 1
    columns[x * size[2] + y] = (columns[x * size[2] + y] or 0) + 1
  end
  for x = 0, size[1] - 1 do writer:u32(slabs[x] or 0) end
  for index = 0, size[1] * size[2] - 1 do writer:u16(columns[index] or 0) end
  return writer:finish()
end

describe('kv6 parser', function()
  it('reads size, pivot and voxel counts of a model with an opening', function()
    local model = load('crate')
    assert.are.same({ 6, 5, 4 }, { model.size_x, model.size_y, model.size_z })
    assert.are.same({ 1.5, 2, 3.25 }, { model.pivot_x, model.pivot_y, model.pivot_z })
    assert.are.equal(95, model.voxel_count)
    assert.are.equal(95, model.color_count)
    assert.are.equal(95, voxel_grid.count_solid(model))
    assert.are.equal(95, voxel_grid.count_surface(model))
  end)

  it('reads voxel colours and leaves air as air', function()
    local model = load('crate')
    assert.are.equal(0xff0000, voxel_grid.color(model, 0, 0, 0))
    assert.are.equal(0x0000ff, voxel_grid.color(model, 5, 4, 3))
    assert.are.equal(0x12ab34, voxel_grid.color(model, 2, 2, 2))
    assert.are.equal(0x8a5a2b, voxel_grid.color(model, 2, 2, 3))
    assert.are.equal(0x8a5a2b, voxel_grid.color(model, 3, 0, 2))
    -- The opening cut in the lid, and the hollow under it.
    assert.is_false(voxel_grid.solid(model, 2, 2, 0))
    assert.is_false(voxel_grid.solid(model, 3, 2, 0))
    assert.is_false(voxel_grid.solid(model, 1, 1, 1))
    assert.is_nil(voxel_grid.color(model, 1, 1, 1))
    assert.is_true(voxel_grid.solid(model, 2, 2, 2))
  end)

  it('treats everything outside the model as air', function()
    local model = load('cube')
    assert.is_false(voxel_grid.solid(model, -1, 0, 0))
    assert.is_false(voxel_grid.solid(model, 0, 4, 0))
    assert.is_false(voxel_grid.solid(model, 0, 0, 4))
    assert.is_nil(voxel_grid.color(model, 4, 0, 0))
  end)

  it('reads a solid cube: only its shell is stored, all of it is solid', function()
    local model = load('cube')
    assert.are.same({ 4, 4, 4 }, { model.size_x, model.size_y, model.size_z })
    assert.are.same({ 2, 2, 2 }, { model.pivot_x, model.pivot_y, model.pivot_z })
    assert.are.equal(64, model.voxel_count)
    assert.are.equal(56, model.color_count)
    assert.are.equal(56, voxel_grid.count_surface(model))
    assert.are.equal(0x336699, voxel_grid.color(model, 0, 3, 1))
    assert.is_true(voxel_grid.solid(model, 1, 1, 1))
    assert.is_nil(voxel_grid.color(model, 1, 1, 1))
  end)

  it('fills the air sealed inside a closed shell', function()
    local model = load('shell')
    assert.are.same({ 11, 11, 11 }, { model.size_x, model.size_y, model.size_z })
    assert.are.same({ 5, 5, 5 }, { model.pivot_x, model.pivot_y, model.pivot_z })
    assert.are.equal(552, model.voxel_count)
    assert.are.equal(552, voxel_grid.count_solid(model))
    assert.are.equal(240, voxel_grid.count_surface(model))
    assert.are.equal(272, model.color_count)
    assert.are.equal(0x40c0e0, voxel_grid.color(model, 5, 5, 1))
    assert.are.equal(0x40c0e0, voxel_grid.color(model, 1, 5, 5))
    assert.are.equal(0x40c0e0, voxel_grid.color(model, 5, 5, 10))
    assert.is_true(voxel_grid.solid(model, 5, 5, 5))
    assert.is_nil(voxel_grid.color(model, 5, 5, 5))
    assert.is_false(voxel_grid.solid(model, 5, 5, 0))
    assert.is_false(voxel_grid.solid(model, 2, 2, 2))
  end)

  it('parses the same bytes to the same model every time', function()
    local data = files.read('tests/fixtures/shell.kv6')
    local a, b = kv6.parse(data), kv6.parse(data)
    for z = 0, 10 do
      for y = 0, 10 do
        for x = 0, 10 do
          assert.are.equal(voxel_grid.solid(a, x, y, z), voxel_grid.solid(b, x, y, z))
          assert.are.equal(voxel_grid.color(a, x, y, z), voxel_grid.color(b, x, y, z))
        end
      end
    end
  end)

  it('reads a hand-built file, columns in file order', function()
    local model = kv6.parse(encode({ 2, 3, 40 }, { 0.5, 1, -2.5 }, {
      { 0, 0, 0, 0x010203 }, { 0, 0, 39, 0xa0b0c0 }, { 0, 2, 5, 0xffffff }, { 1, 1, 33, 0x000001 },
    }))
    assert.are.same({ 0.5, 1, -2.5 }, { model.pivot_x, model.pivot_y, model.pivot_z })
    assert.are.equal(4, model.voxel_count)
    assert.are.equal(0x010203, voxel_grid.color(model, 0, 0, 0))
    assert.are.equal(0xa0b0c0, voxel_grid.color(model, 0, 0, 39))
    assert.are.equal(0xffffff, voxel_grid.color(model, 0, 2, 5))
    assert.are.equal(0x000001, voxel_grid.color(model, 1, 1, 33))
    assert.is_false(voxel_grid.solid(model, 1, 1, 32))
    assert.is_false(voxel_grid.solid(model, 1, 0, 0))
  end)

  describe('rejects', function()
    local good = files.read('tests/fixtures/crate.kv6')

    local function rejects(data, expected)
      local ok, problem = pcall(kv6.parse, data)
      assert.is_false(ok, 'the parser accepted bad data')
      assert.is_truthy(tostring(problem):find(expected, 1, true),
        ("error '%s' does not mention '%s'"):format(tostring(problem), expected))
    end

    it('input that is not a string', function()
      assert.has_error(function() kv6.parse(nil) end)
      assert.has_error(function() kv6.parse({}) end)
    end)

    it('a wrong magic', function()
      rejects('Kvxx' .. good:sub(5), 'not a KV6 model')
    end)

    it('a file shorter than its header', function()
      rejects(good:sub(1, 20), 'truncated header')
      rejects('', 'truncated header')
    end)

    it('truncated voxel data and tables', function()
      rejects(good:sub(1, 200), 'truncated')
      rejects(good:sub(1, #good - 1), 'truncated')
    end)

    it('bytes after the end', function()
      rejects(good .. 'x', 'unexpected bytes')
    end)

    it('sizes of zero or beyond what is supported', function()
      rejects(encode({ 0, 1, 1 }, { 0, 0, 0 }, {}), 'invalid size')
      rejects(encode({ 1, 5000, 1 }, { 0, 0, 0 }, {}):sub(1, 64), 'invalid size')
      rejects(encode({ 4096, 4096, 2 }, { 0, 0, 0 }, {}):sub(1, 64), 'more than')
    end)

    it('a pivot that is not a finite point', function()
      rejects(encode({ 1, 1, 1 }, { 0, 0 / 0, 0 }, {}), 'pivot')
      rejects(encode({ 1, 1, 1 }, { math.huge, 0, 0 }, {}), 'pivot')
    end)

    it('a voxel below the model', function()
      rejects(encode({ 1, 1, 4 }, { 0, 0, 0 }, { { 0, 0, 4, 0 } }), 'below the model')
    end)

    it('a column that is not sorted by z', function()
      rejects(encode({ 1, 1, 4 }, { 0, 0, 0 }, { { 0, 0, 2, 0 }, { 0, 0, 1, 0 } }), 'not sorted')
      rejects(encode({ 1, 1, 4 }, { 0, 0, 0 }, { { 0, 0, 2, 0 }, { 0, 0, 2, 0 } }), 'not sorted')
    end)

    it('column counts that disagree with the voxel count', function()
      local data = encode({ 1, 2, 4 }, { 0, 0, 0 }, { { 0, 0, 1, 0 }, { 0, 1, 1, 0 } })
      rejects(data:sub(1, #data - 2) .. '\0\0', 'the columns hold 1 voxels, the header says 2')
    end)

    it('slab counts that disagree with the columns', function()
      local data = encode({ 2, 1, 4 }, { 0, 0, 0 }, { { 0, 0, 1, 0 }, { 1, 0, 1, 0 } })
      local slabs_at = 32 + 2 * 8
      local broken = data:sub(1, slabs_at) .. string.char(2, 0, 0, 0, 0, 0, 0, 0) .. data:sub(slabs_at + 9)
      rejects(broken, 'x slab 0')
    end)
  end)
end)

local files = require 'src.util.files'

describe('files', function()
  it('reads a project file whole, byte for byte', function()
    local data = files.read('tests/fixtures/cube.kv6')
    assert.are.equal(528, #data)
    assert.are.equal('Kvxl', data:sub(1, 4))
  end)

  it('names the path when the file cannot be read', function()
    local ok, problem = pcall(files.read, 'tests/fixtures/no_such_file.kv6')
    assert.is_false(ok)
    assert.is_truthy(problem:find('tests/fixtures/no_such_file.kv6', 1, true))
  end)

  it('refuses something that is not a path', function()
    assert.has_error(function() files.read(nil) end)
    assert.has_error(function() files.read('') end)
  end)

  it('reads through the engine filesystem when there is one', function()
    local asked
    _G.lovr = { filesystem = { read = function(path) asked = path return 'engine bytes' end } }
    local ok, data = pcall(files.read, 'assets/maps/some.vxl')
    _G.lovr = nil
    assert.is_true(ok)
    assert.are.equal('engine bytes', data)
    assert.are.equal('assets/maps/some.vxl', asked)
  end)

  it('names the path when the engine cannot read the file', function()
    _G.lovr = { filesystem = { read = function() return nil, 'not found' end } }
    local ok, problem = pcall(files.read, 'assets/maps/missing.vxl')
    _G.lovr = nil
    assert.is_false(ok)
    assert.is_truthy(problem:find('assets/maps/missing.vxl', 1, true))
  end)
end)

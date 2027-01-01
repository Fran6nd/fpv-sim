local config = require 'src.util.config'

describe('config', function()
  local schema = { mass = 'number', name = 'string', note = 'string?', rates = { max = 'number' } }

  it('accepts data matching the schema and returns it', function()
    local data = { mass = 1, name = 'quad', rates = { max = 500 } }
    assert.are.equal(data, config.validate('test', data, schema))
  end)

  it('names the source and field when a field is missing', function()
    local ok, problem = pcall(config.validate, 'data.kinds.quad', { name = 'q', rates = { max = 1 } }, schema)
    assert.is_false(ok)
    assert.matches('data.kinds.quad', problem, 1, true)
    assert.matches("'mass'", problem, 1, true)
  end)

  it('names nested fields by path', function()
    local ok, problem = pcall(config.validate, 'src', { mass = 1, name = 'q', rates = { max = 'fast' } }, schema)
    assert.is_false(ok)
    assert.matches("'rates.max'", problem, 1, true)
  end)

  it('rejects wrong types, NaN and non-table sections', function()
    assert.has_error(function() config.validate('s', { mass = '1', name = 'q', rates = { max = 1 } }, schema) end)
    assert.has_error(function() config.validate('s', { mass = 0 / 0, name = 'q', rates = { max = 1 } }, schema) end)
    assert.has_error(function() config.validate('s', { mass = 1, name = 'q', rates = 5 }, schema) end)
    assert.has_error(function() config.validate('s', 'not a table', schema) end)
  end)

  it('allows optional fields to be absent but not mistyped', function()
    assert.has_no.errors(function() config.validate('s', { mass = 1, name = 'q', rates = { max = 1 } }, schema) end)
    assert.has_error(function() config.validate('s', { mass = 1, name = 'q', note = 3, rates = { max = 1 } }, schema) end)
  end)

  it('loads data modules and reports missing ones by name', function()
    assert.is_table(config.load('data.game', { tick_rate = 'number' }))
    local ok, problem = pcall(config.load, 'data.does_not_exist')
    assert.is_false(ok)
    assert.matches('data.does_not_exist', problem, 1, true)
  end)
end)

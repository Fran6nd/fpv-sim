-- Data file loading and validation. Data files are plain Lua modules under data/
-- that return a table; they are validated against a schema so a typo fails at load
-- time with the file and field named, not later inside the simulation.
--
-- A schema maps field name -> expected type name, or -> nested schema table.
-- A type name ending in '?' marks the field optional.

local config = {}

local function check(source, path, value, expected)
  if type(expected) == 'table' then
    if type(value) ~= 'table' then
      error(("config %s: '%s' must be a table, got %s"):format(source, path, type(value)), 0)
    end
    config.validate(source, value, expected, path .. '.')
    return
  end

  local optional = expected:sub(-1) == '?'
  local type_name = optional and expected:sub(1, -2) or expected
  if value == nil and optional then
    return
  end
  if type(value) ~= type_name then
    error(("config %s: '%s' must be a %s, got %s"):format(source, path, type_name, type(value)), 0)
  end
  if type_name == 'number' and value ~= value then
    error(("config %s: '%s' is not a number"):format(source, path), 0)
  end
end

function config.validate(source, data, schema, prefix)
  prefix = prefix or ''
  if type(data) ~= 'table' then
    error(('config %s: expected a table, got %s'):format(source, type(data)), 0)
  end
  for field, expected in pairs(schema) do
    check(source, prefix .. field, data[field], expected)
  end
  return data
end

function config.load(module_name, schema)
  local ok, data = pcall(require, module_name)
  if not ok then
    error(("config: cannot load '%s': %s"):format(module_name, tostring(data)), 0)
  end
  if schema then
    config.validate(module_name, data, schema)
  elseif type(data) ~= 'table' then
    error(("config %s: expected a table, got %s"):format(module_name, type(data)), 0)
  end
  return data
end

return config

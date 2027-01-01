-- Game settings for specs: the shipped data/game.lua values with overrides, so
-- a spec states only what it depends on.

local shipped = require 'data.game'

local settings = {}

local function copy(value)
  if type(value) ~= 'table' then
    return value
  end
  local result = {}
  for key, inner in pairs(value) do
    result[key] = copy(inner)
  end
  return result
end

local function merge(target, overrides)
  for key, value in pairs(overrides) do
    if type(value) == 'table' and type(target[key]) == 'table' then
      merge(target[key], value)
    else
      target[key] = value
    end
  end
  return target
end

function settings.with(overrides)
  return merge(copy(shipped), overrides or {})
end

return settings

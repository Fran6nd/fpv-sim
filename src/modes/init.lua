-- Mode registry. Loads a mode by id and checks it against the mode contract so a
-- malformed mode fails at load time instead of in the middle of a session.
--
-- A mode is the file src/modes/<id>.lua plus its data in data/modes/<id>.lua.

local config = require 'src.util.config'

local modes = {}

local REQUIRED_FUNCTIONS = { 'load', 'step', 'on_event', 'finished' }

local function check_id(id)
  if type(id) ~= 'string' or not id:match('^[%w_]+$') then
    error(("modes: invalid mode id '%s'"):format(tostring(id)), 3)
  end
end

function modes.load(id)
  check_id(id)
  local ok, mode = pcall(require, 'src.modes.' .. id)
  if not ok then
    error(("modes: cannot load mode '%s': %s"):format(id, tostring(mode)), 0)
  end
  if type(mode) ~= 'table' then
    error(("modes: mode '%s' must return a table"):format(id), 0)
  end
  if mode.id ~= id then
    error(("modes: mode file '%s' declares id '%s'"):format(id, tostring(mode.id)), 0)
  end
  for _, name in ipairs(REQUIRED_FUNCTIONS) do
    if type(mode[name]) ~= 'function' then
      error(("modes: mode '%s' is missing function '%s'"):format(id, name), 0)
    end
  end
  if mode.draw ~= nil and type(mode.draw) ~= 'function' then
    error(("modes: mode '%s' has a non-function 'draw'"):format(id), 0)
  end
  return mode
end

function modes.config(id)
  check_id(id)
  return config.load('data.modes.' .. id)
end

return modes

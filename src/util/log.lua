-- Minimal leveled logger. Writes to stdout so it works with and without a window.

local log = {}

local LEVELS = { debug = 1, info = 2, warn = 3, error = 4 }
local threshold = LEVELS.info

function log.set_level(name)
  local level = LEVELS[name]
  if not level then
    error(("log: unknown level '%s'"):format(tostring(name)), 2)
  end
  threshold = level
end

local function emit(name, fmt, ...)
  if LEVELS[name] < threshold then
    return
  end
  io.stdout:write(('[%s] %s\n'):format(name, fmt:format(...)))
  io.stdout:flush()
end

function log.debug(fmt, ...) emit('debug', fmt, ...) end
function log.info(fmt, ...) emit('info', fmt, ...) end
function log.warn(fmt, ...) emit('warn', fmt, ...) end
function log.error(fmt, ...) emit('error', fmt, ...) end

return log

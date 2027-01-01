-- Real process runner used by the goggles link (src/bridge/goggles_link.lua).
-- Runs external programs and tracks a long-running one by its process id.
-- Client-side only; the headless server never touches it.
--
-- Interface (a fake with the same shape is used in tests):
--   run(argv)       -> ok (boolean), output (string), code (number)
--                      runs to completion, capturing stdout and stderr
--   spawn(argv)     -> handle | nil, error
--                      starts a background process, returns a handle
--   running(handle) -> boolean
--   stop(handle)    -> boolean

local process = {}

-- Quotes one argument for /bin/sh: wrap in single quotes, escaping any single
-- quote within. Keeps paths with spaces and odd characters intact.
local function shell_quote(argument)
  return "'" .. tostring(argument):gsub("'", "'\\''") .. "'"
end

local function command_line(argv)
  local quoted = {}
  for index = 1, #argv do
    quoted[index] = shell_quote(argv[index])
  end
  return table.concat(quoted, ' ')
end

local function is_posix()
  return package.config:sub(1, 1) == '/'
end

-- os.execute reports success as the boolean true on Lua 5.2 and later, but as
-- the exit code 0 on LuaJIT (Lua 5.1 semantics). Accept both.
local function succeeded(result)
  return result == true or result == 0
end

-- Runs to completion, capturing stdout and stderr. The exit code is carried out
-- through a marker the shell prints after the command, because LuaJIT's
-- pipe:close() does not report it (it returns only success, Lua 5.1 semantics).
function process.run(argv)
  local marker = '__rc__'
  local line = command_line(argv) .. ' 2>&1; printf "\\n%s%d" ' .. marker .. ' "$?"'
  local pipe = io.popen(line, 'r')
  if not pipe then
    return false, 'could not start ' .. tostring(argv[1]), -1
  end
  local all = pipe:read('*a') or ''
  pipe:close()
  local output, code = all:match('^(.*)\n' .. marker .. '(%-?%d+)$')
  if not code then
    return false, all, -1
  end
  code = tonumber(code)
  return code == 0, output, code
end

-- Starts a background process. On POSIX the shell reports its pid through $!,
-- which becomes the handle. Other platforms are not supported yet and fail
-- loudly rather than pretend the link started.
function process.spawn(argv)
  if not is_posix() then
    return nil, 'background streaming is only supported on macOS and Linux'
  end
  local launcher = command_line(argv) .. ' >/dev/null 2>&1 & printf %d "$!"'
  local pipe = io.popen(launcher, 'r')
  if not pipe then
    return nil, 'could not start ' .. tostring(argv[1])
  end
  local pid = tonumber(pipe:read('*a'))
  pipe:close()
  if not pid or pid <= 0 then
    return nil, 'the process did not start'
  end
  return { pid = pid }
end

function process.running(handle)
  if not (handle and handle.pid) then
    return false
  end
  return succeeded(os.execute('kill -0 ' .. handle.pid .. ' 2>/dev/null'))
end

function process.stop(handle)
  if not (handle and handle.pid) then
    return false
  end
  return succeeded(os.execute('kill ' .. handle.pid .. ' 2>/dev/null'))
end

return process

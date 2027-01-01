-- The pilot-editable part of the goggles link configuration: the helper path
-- and the stream endpoint (host, port, fps, bitrate). It starts from the
-- defaults in data/input/goggles.lua, validates every change, and converts to
-- and from the text saved between runs. The command templates (detect_args,
-- install_args, stream_args) are not edited here; they are carried through from
-- the defaults so link_settings() can hand the link a complete table.
--
-- No file access here; callers pass the saved text in and out, the same way the
-- pilot options do (src/util/options.lua).

local goggles_settings = {}

-- Validation bounds for the numeric fields. A port is a TCP/UDP port number; a
-- frame rate and a bitrate are whole, positive, and capped well above any real
-- setting so a stray extra digit is caught rather than sent to the encoder.
local MIN_PORT, MAX_PORT = 1, 65535
local MIN_FPS, MAX_FPS = 1, 240
local MIN_BITRATE_KBPS, MAX_BITRATE_KBPS = 1, 1000000

local function trim(text)
  return (text:gsub('^%s+', ''):gsub('%s+$', ''))
end

-- A whole, non-negative number written in plain digits, or nil when the text is
-- anything else (blank, signed, fractional, hex, trailing letters).
local function whole_number(text)
  local digits = trim(text)
  if not digits:match('^%d+$') then
    return nil
  end
  return tonumber(digits)
end

local function parse_helper(text)
  -- Any path; empty means the link is unset and stays disabled.
  return trim(text)
end

local function parse_host(text)
  local host = trim(text)
  if host == '' then
    return nil, 'Host must not be empty'
  end
  return host
end

local function whole_in_range(text, low, high, message)
  local value = whole_number(text)
  if not value or value < low or value > high then
    return nil, message
  end
  return value
end

local function parse_port(text)
  return whole_in_range(text, MIN_PORT, MAX_PORT,
    ('Port must be a whole number from %d to %d'):format(MIN_PORT, MAX_PORT))
end

local function parse_fps(text)
  return whole_in_range(text, MIN_FPS, MAX_FPS,
    ('FPS must be a whole number from %d to %d'):format(MIN_FPS, MAX_FPS))
end

local function parse_bitrate(text)
  return whole_in_range(text, MIN_BITRATE_KBPS, MAX_BITRATE_KBPS,
    ('Bitrate must be a whole number from %d to %d kbps'):format(MIN_BITRATE_KBPS, MAX_BITRATE_KBPS))
end

-- The editable fields, in the order they are saved. `type` is the type each
-- field's default must have in data/input/goggles.lua; `parse(text)` validates
-- and normalises pilot input, returning the value, or nil and a reason.
local FIELDS = {
  { key = 'helper', type = 'string', parse = parse_helper },
  { key = 'host', type = 'string', parse = parse_host },
  { key = 'port', type = 'number', parse = parse_port },
  { key = 'fps', type = 'number', parse = parse_fps },
  { key = 'bitrate_kbps', type = 'number', parse = parse_bitrate },
}

-- The command templates carried through from the defaults unchanged.
local TEMPLATES = { 'detect_args', 'install_args', 'stream_args' }

local function field_for(key)
  for _, field in ipairs(FIELDS) do
    if field.key == key then
      return field
    end
  end
  return nil
end

local Settings = {}
Settings.__index = Settings

-- defaults: a data/input/goggles.lua table. Its editable fields seed the
-- values and must themselves be valid; its command templates are kept as-is.
function goggles_settings.new(defaults)
  if type(defaults) ~= 'table' then
    error(('goggles settings: defaults must be a table, got %s'):format(type(defaults)), 0)
  end
  local self = setmetatable({ defaults = defaults, values = {} }, Settings)
  for _, field in ipairs(FIELDS) do
    local raw = defaults[field.key]
    if type(raw) ~= field.type then
      error(("goggles settings: default '%s' must be a %s, got %s"):format(
        field.key, field.type, type(raw)), 0)
    end
    local value, problem = field.parse(tostring(raw))
    if problem then
      error(("goggles settings: default '%s' is invalid: %s"):format(field.key, problem), 0)
    end
    self.values[field.key] = value
  end
  for _, name in ipairs(TEMPLATES) do
    if type(defaults[name]) ~= 'table' then
      error(("goggles settings: default '%s' must be a table, got %s"):format(
        name, type(defaults[name])), 0)
    end
  end
  return self
end

-- A copy of the current editable values, keyed by field.
function Settings:snapshot()
  local out = {}
  for _, field in ipairs(FIELDS) do
    out[field.key] = self.values[field.key]
  end
  return out
end

-- Applies pilot input to one field. Returns true, or false and a reason the
-- text was rejected; on rejection the field keeps its previous value.
function Settings:set(key, text)
  local field = field_for(key)
  if not field then
    error(("goggles settings: unknown field '%s'"):format(tostring(key)), 2)
  end
  if type(text) ~= 'string' then
    error(("goggles settings: '%s' must be set from a string, got %s"):format(key, type(text)), 2)
  end
  local value, problem = field.parse(text)
  if problem then
    return false, problem
  end
  self.values[key] = value
  return true
end

-- The complete settings table the goggles link expects: the current editable
-- values plus the command templates carried through from the defaults.
function Settings:link_settings()
  local defaults = self.defaults
  return {
    helper = self.values.helper,
    detect_args = defaults.detect_args,
    install_args = defaults.install_args,
    stream_args = defaults.stream_args,
    host = self.values.host,
    port = self.values.port,
    fps = self.values.fps,
    bitrate_kbps = self.values.bitrate_kbps,
  }
end

-- True while no helper path is set, so the link stays disabled.
function Settings:disabled()
  return self.values.helper == ''
end

-- Text form for saving: one 'key=value' line per field, in field order.
function Settings:encode()
  local lines = {}
  for index, field in ipairs(FIELDS) do
    lines[index] = ('%s=%s'):format(field.key, tostring(self.values[field.key]))
  end
  return table.concat(lines, '\n') .. '\n'
end

-- Applies saved text. A line that names no field, cannot be read, or carries a
-- value that fails validation is skipped and reported, and that field keeps its
-- default, so a missing, partial or corrupt file never blocks startup. Returns
-- the list of problems (empty when everything applied).
function Settings:decode(text)
  local problems = {}
  for line in text:gmatch('[^\r\n]+') do
    local key, value = line:match('^([%w_]+)=(.*)$')
    if not key then
      problems[#problems + 1] = ("unreadable line '%s'"):format(line)
    elseif not field_for(key) then
      problems[#problems + 1] = ("unknown setting '%s'"):format(key)
    else
      local ok, problem = self:set(key, value)
      if not ok then
        problems[#problems + 1] = ('%s: %s'):format(key, problem)
      end
    end
  end
  return problems
end

return goggles_settings

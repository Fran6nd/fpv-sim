-- Release versions. The client, the server and the published server list all
-- carry a calendar version of the shape YYYY.MM.DD.n: the release date and the
-- number of the build made that day, counted from 0.
--
-- A release build reads its version from src/util/version_stamp.lua, which
-- scripts/stamp-version.sh writes and git ignores. A working tree with no
-- stamp reports today's date with build 0 and the suffix '-dev'.

local version = {}

local STAMP_MODULE = 'src.util.version_stamp'
local DEV_SUFFIX = '-dev'
local PATTERN = '^(%d%d%d%d)%.(%d%d)%.(%d%d)%.(%d+)$'
local DAYS_IN_MONTH = { 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
local ORDER = { 'year', 'month', 'day', 'build' }

local function is_whole(value)
  return type(value) == 'number' and value == math.floor(value) and value >= 0
end

local function check(parts)
  if type(parts) ~= 'table' then
    return ('expected a table, got %s'):format(type(parts))
  end
  for _, field in ipairs(ORDER) do
    if not is_whole(parts[field]) then
      return ("'%s' must be a whole number, got %s"):format(field, tostring(parts[field]))
    end
  end
  if parts.year < 1000 or parts.year > 9999 then
    return ('year %d is not four digits'):format(parts.year)
  end
  if parts.month < 1 or parts.month > 12 then
    return ('month %d is out of range'):format(parts.month)
  end
  if parts.day < 1 or parts.day > DAYS_IN_MONTH[parts.month] then
    return ('day %d is out of range for month %d'):format(parts.day, parts.month)
  end
  return nil
end

-- parts: { year, month, day, build, dev = true|nil }. Returns 'YYYY.MM.DD.n',
-- with '-dev' appended for a development build.
function version.format(parts)
  local problem = check(parts)
  if problem then
    error('version: ' .. problem, 2)
  end
  local text = ('%04d.%02d.%02d.%d'):format(parts.year, parts.month, parts.day, parts.build)
  return parts.dev and text .. DEV_SUFFIX or text
end

-- Returns { year, month, day, build, dev } for 'YYYY.MM.DD.n' (optionally
-- followed by '-dev'), or nil and a message when the text is not a version.
function version.parse(text)
  if type(text) ~= 'string' then
    return nil, ('version: expected a string, got %s'):format(type(text))
  end
  local body, dev = text, false
  if text:sub(-#DEV_SUFFIX) == DEV_SUFFIX then
    body, dev = text:sub(1, -#DEV_SUFFIX - 1), true
  end
  local year, month, day, build = body:match(PATTERN)
  if not year then
    return nil, ("version: '%s' is not of the shape YYYY.MM.DD.n"):format(text)
  end
  local parts = {
    year = tonumber(year), month = tonumber(month), day = tonumber(day), build = tonumber(build), dev = dev,
  }
  local problem = check(parts)
  if problem then
    return nil, ("version: '%s': %s"):format(text, problem)
  end
  return parts
end

local function parts_of(value)
  if type(value) == 'table' then
    local problem = check(value)
    if problem then
      error('version: ' .. problem, 3)
    end
    return value
  end
  local parts, problem = version.parse(value)
  if not parts then
    error(problem, 3)
  end
  return parts
end

-- Orders two versions (strings or parsed tables): -1 when a is older, 0 when
-- they are the same release, 1 when a is newer. The '-dev' suffix is ignored.
function version.compare(a, b)
  local left, right = parts_of(a), parts_of(b)
  for _, field in ipairs(ORDER) do
    if left[field] ~= right[field] then
      return left[field] < right[field] and -1 or 1
    end
  end
  return 0
end

-- True when both versions were released on the same day, whatever the build.
function version.same_day(a, b)
  local left, right = parts_of(a), parts_of(b)
  return left.year == right.year and left.month == right.month and left.day == right.day
end

-- The version of a working tree that was never stamped. date: the table
-- os.date('*t') returns.
function version.development(date)
  return version.format({ year = date.year, month = date.month, day = date.day, build = 0, dev = true })
end

local function read_stamp()
  local ok, stamp = pcall(require, STAMP_MODULE)
  if ok then
    return stamp
  end
  if tostring(stamp):find(("module '%s' not found"):format(STAMP_MODULE), 1, true) then
    return nil
  end
  error(('version: cannot load %s: %s'):format(STAMP_MODULE, tostring(stamp)), 0)
end

-- The version of this build: the stamped one, or the development version.
function version.current()
  local stamp = read_stamp()
  if stamp == nil then
    return version.development(os.date('*t'))
  end
  local parts, problem = version.parse(stamp)
  if not parts then
    error(('%s (in %s)'):format(problem, STAMP_MODULE), 0)
  end
  return version.format(parts)
end

return version

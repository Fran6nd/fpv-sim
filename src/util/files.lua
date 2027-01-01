-- Reads project files by their path relative to the project root.
--
-- Under the engine the read goes through its virtual filesystem, so it works
-- from a source directory and from inside a packaged archive alike, on the
-- client and on the headless server. Without the engine (unit tests on plain
-- LuaJIT) the path is opened relative to the working directory.

local files = {}

local function read_with_engine(filesystem, path)
  local data, problem = filesystem.read(path)
  if type(data) ~= 'string' then
    error(("files: cannot read '%s': %s"):format(path, tostring(problem or 'no such file')), 0)
  end
  return data
end

local function read_from_disk(path)
  local file, problem = io.open(path, 'rb')
  if not file then
    error(("files: cannot read '%s': %s"):format(path, tostring(problem)), 0)
  end
  local data = file:read('*a')
  file:close()
  if not data then
    error(("files: cannot read '%s': reading failed"):format(path), 0)
  end
  return data
end

-- Returns the whole file as a string, or raises an error naming the path.
function files.read(path)
  if type(path) ~= 'string' or path == '' then
    error(('files: a path must be a non-empty string, got %s'):format(tostring(path)), 2)
  end
  local engine = rawget(_G, 'lovr')
  if engine and engine.filesystem then
    return read_with_engine(engine.filesystem, path)
  end
  return read_from_disk(path)
end

return files

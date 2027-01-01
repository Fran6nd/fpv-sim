-- Binding to the native goggles video encoder (native/goggles_encoder), which
-- turns RGBA frames into an H.264 stream sent as RTP over UDP. Client only: the
-- headless server never loads it.
--
-- The library is built by scripts/build-goggles-encoder.sh and sits next to the
-- engine binary. When it is missing, or has no encoder for this platform,
-- start() returns nil and the reason; it never pretends to stream.
--
-- Interface (a fake with the same shape is used in tests):
--   start(width, height, fps, bitrate_kbps, host, port) -> stream | nil, reason
--   stream:push(pixels, stride, time) -> boolean   one RGBA frame, rows top first
--   stream:stats() -> table                        counters and the last error
--   stream:stop()                                  flushes and releases everything
--
-- Ownership: push copies the pixels before it returns, so the caller keeps its
-- image. A stream owns the native session until stop(); one that is dropped
-- without stop() is released by the garbage collector.

local ffi = require 'ffi'

ffi.cdef [[
  typedef struct goggles_encoder goggles_encoder;

  typedef struct goggles_encoder_config {
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    uint32_t bitrate_kbps;
    const char* host;
    uint16_t port;
  } goggles_encoder_config;

  typedef struct goggles_encoder_stats {
    uint64_t frames_pushed;
    uint64_t frames_encoded;
    uint64_t keyframes;
    uint64_t packets_sent;
    uint64_t bytes_sent;
    uint64_t send_errors;
    char last_error[160];
  } goggles_encoder_stats;

  const char* goggles_encoder_backend(void);
  goggles_encoder* goggles_encoder_start(const goggles_encoder_config* config, char* error, size_t error_size);
  int goggles_encoder_push_rgba(goggles_encoder* encoder, const uint8_t* pixels, size_t stride, double timestamp_seconds);
  void goggles_encoder_get_stats(goggles_encoder* encoder, goggles_encoder_stats* stats);
  void goggles_encoder_stop(goggles_encoder* encoder);
]]

local goggles_encoder = {}

local ERROR_SIZE = 160
local LIBRARY_FILES = {
  OSX = 'goggles_encoder.dylib',
  Windows = 'goggles_encoder.dll',
}
local DEFAULT_LIBRARY_FILE = 'goggles_encoder.so'
-- Where the build puts the library, relative to the project directory.
local BUILD_DIRECTORY = 'build/client/bin'

local library, load_problem

local function directory_of(path)
  return path and path:match('^(.*)[/\\][^/\\]*$') or nil
end

-- Candidate library paths, most specific first: next to the engine binary,
-- then the build output under the project directory (for an engine binary
-- that lives elsewhere). Either argument may be nil.
function goggles_encoder.library_paths(os_name, executable_path, project_directory)
  local file = LIBRARY_FILES[os_name] or DEFAULT_LIBRARY_FILE
  local paths = {}
  local beside_engine = directory_of(executable_path)
  if beside_engine then
    paths[#paths + 1] = beside_engine .. '/' .. file
  end
  if project_directory then
    paths[#paths + 1] = project_directory .. '/' .. BUILD_DIRECTORY .. '/' .. file
  end
  return paths
end

local function default_paths()
  local filesystem = rawget(_G, 'lovr') and lovr.filesystem
  if not filesystem then
    return {}
  end
  return goggles_encoder.library_paths(ffi.os, filesystem.getExecutablePath(), filesystem.getSource())
end

-- Opens the first library that loads from `paths`. Returns it, or nil and why
-- none could be opened.
function goggles_encoder.open(paths)
  local problems = {}
  for _, path in ipairs(paths) do
    local ok, result = pcall(ffi.load, path)
    if ok then
      return result
    end
    problems[#problems + 1] = tostring(result)
  end
  if #problems == 0 then
    return nil, 'the goggles encoder library was not found'
  end
  return nil, 'the goggles encoder library could not be loaded: ' .. table.concat(problems, '; ')
end

local function load()
  if not library and not load_problem then
    library, load_problem = goggles_encoder.open(default_paths())
  end
  return library, load_problem
end

-- Name of the platform encoder in the loaded library ('videotoolbox',
-- 'media-foundation', 'vaapi' or 'none'), or nil and why it is not loaded.
function goggles_encoder.backend()
  local lib, problem = load()
  if not lib then
    return nil, problem
  end
  return ffi.string(lib.goggles_encoder_backend())
end

local Stream = {}
Stream.__index = Stream

function Stream:push(pixels, stride, time)
  if not self.session then
    return false
  end
  return self.library.goggles_encoder_push_rgba(
    self.session, ffi.cast('const uint8_t*', pixels), stride, time) == 1
end

function Stream:stats()
  local raw = self.raw_stats
  self.library.goggles_encoder_get_stats(self.session, raw)
  return {
    frames_pushed = tonumber(raw.frames_pushed),
    frames_encoded = tonumber(raw.frames_encoded),
    keyframes = tonumber(raw.keyframes),
    packets_sent = tonumber(raw.packets_sent),
    bytes_sent = tonumber(raw.bytes_sent),
    send_errors = tonumber(raw.send_errors),
    last_error = ffi.string(raw.last_error),
  }
end

function Stream:stop()
  if self.session then
    self.library.goggles_encoder_stop(ffi.gc(self.session, nil))
    self.session = nil
  end
end

-- Starts a stream on an already opened library. Separate from start() so the
-- library can be supplied directly.
function goggles_encoder.start_with(lib, width, height, fps, bitrate_kbps, host, port)
  local config = ffi.new('goggles_encoder_config', {
    width = width, height = height, fps = fps, bitrate_kbps = bitrate_kbps, host = host, port = port,
  })
  local problem = ffi.new('char[?]', ERROR_SIZE)
  local session = lib.goggles_encoder_start(config, problem, ERROR_SIZE)
  if session == nil then
    return nil, ffi.string(problem)
  end
  return setmetatable({
    library = lib,
    session = ffi.gc(session, lib.goggles_encoder_stop),
    raw_stats = ffi.new('goggles_encoder_stats'),
    width = width,
    height = height,
  }, Stream)
end

function goggles_encoder.start(width, height, fps, bitrate_kbps, host, port)
  local lib, problem = load()
  if not lib then
    return nil, problem
  end
  return goggles_encoder.start_with(lib, width, height, fps, bitrate_kbps, host, port)
end

return goggles_encoder

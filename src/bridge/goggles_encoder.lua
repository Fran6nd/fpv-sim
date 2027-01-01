-- Binding to the native goggles video encoder (native/goggles_encoder), which
-- turns RGBA frames into an H.264 stream sent as RTP over UDP. Client only: the
-- headless server never loads it.
--
-- The encoder is the `goggles_encoder` plugin of the client engine, built with
-- it by scripts/build-lovr.sh and loaded with `require`. On an engine without
-- the plugin (a stock LÖVR, or the server build), or where the plugin has no
-- encoder for this platform, start() returns nil and the reason; it never
-- pretends to stream.
--
-- Interface (a fake with the same shape is used in tests):
--   start(width, height, fps, bitrate_kbps, host, port) -> stream | nil, reason
--   stream:push(pixels, stride, time) -> boolean   one RGBA frame, rows top first
--   stream:stats() -> table                        counters and the last error
--   stream:stop()                                  flushes and releases everything
--   stream.width, stream.height                    the frame size it was opened for
--
-- `pixels` is what the plugin accepts: the pointer of an engine Image or Blob
-- (a light userdata), or a string.
--
-- Ownership: push copies the pixels before it returns, so the caller keeps its
-- image. A stream owns the native session until stop(); one that is dropped
-- without stop() is released by the garbage collector.

local goggles_encoder = {}

local PLUGIN_NAME = 'goggles_encoder'

local plugin, load_problem

-- Loads the plugin with `loader`, a function like `require`. Returns the
-- module, or nil and why this engine does not have it.
function goggles_encoder.open(loader)
  local ok, result = pcall(loader, PLUGIN_NAME)
  if not ok then
    -- The loader lists every place it searched; the first line says enough.
    local summary = tostring(result):match('^[^\n]*'):gsub(':$', '')
    return nil, 'the goggles encoder is not built into this engine: ' .. summary
  end
  if type(result) ~= 'table' or type(result.start) ~= 'function' then
    return nil, ("the '%s' module this engine loaded is not the goggles encoder"):format(PLUGIN_NAME)
  end
  return result
end

local function load()
  if not plugin and not load_problem then
    plugin, load_problem = goggles_encoder.open(require)
  end
  return plugin, load_problem
end

-- Name of the platform encoder in the plugin ('videotoolbox',
-- 'media-foundation', 'vaapi' or 'none'), or nil and why it is not loaded.
function goggles_encoder.backend()
  local module, problem = load()
  if not module then
    return nil, problem
  end
  return module.backend()
end

local Stream = {}
Stream.__index = Stream

function Stream:push(pixels, stride, time)
  return self.session:push(pixels, stride, time)
end

function Stream:stats()
  return self.session:stats()
end

function Stream:stop()
  self.session:stop()
end

-- Starts a stream on an already loaded plugin module. Separate from start() so
-- the module can be supplied directly.
function goggles_encoder.start_with(module, width, height, fps, bitrate_kbps, host, port)
  local session, problem = module.start(width, height, fps, bitrate_kbps, host, port)
  if not session then
    return nil, problem
  end
  return setmetatable({ session = session, width = width, height = height }, Stream)
end

function goggles_encoder.start(width, height, fps, bitrate_kbps, host, port)
  local module, problem = load()
  if not module then
    return nil, problem
  end
  return goggles_encoder.start_with(module, width, height, fps, bitrate_kbps, host, port)
end

return goggles_encoder

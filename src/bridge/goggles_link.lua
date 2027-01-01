-- Drives an external goggles link helper from the app (see data/input/goggles.lua).
--
-- This module contains no goggles-specific logic of its own: it builds command
-- lines from the configuration, runs the helper the pilot supplied, and tracks
-- what state the link is in. The helper does its own work; this module only
-- starts and stops it and reports progress.
--
-- While the link is streaming it also produces the video the helper forwards:
-- the FPV video target is encoded to H.264 and sent as RTP over UDP to the
-- configured host and port (see data/input/goggles.lua for the wire format).
-- The client calls capture() after drawing each frame and poll() once per
-- update; both do nothing while the link is stopped.
--
-- All process work goes through a `runner`, and all encoding through an
-- `encoder`, so the state machine is testable without launching anything. The
-- defaults (src/bridge/process.lua, src/bridge/goggles_encoder.lua) run real
-- programs and the native encoder; tests pass fakes.
--
-- States (link:status() returns these):
--   configured   false when `helper` is empty; the link is unavailable
--   goggles      'unknown' | 'ready' | 'absent'   last detect() result
--   recorder     'unknown' | 'installing' | 'installed' | 'failed'
--   stream       'stopped' | 'streaming'
--   video        while streaming: frames captured, delivered and skipped, and
--                the last video problem if any; nil while stopped
--   message      last human-readable line for the setup screen

local config = require 'src.util.config'
local video_feed = require 'src.bridge.video_feed'

local goggles_link = {}

local ARG_LIST = 'table'
local SCHEMA = {
  helper = 'string',
  detect_args = ARG_LIST,
  install_args = ARG_LIST,
  stream_args = ARG_LIST,
  host = 'string',
  port = 'number',
  fps = 'number',
  bitrate_kbps = 'number',
}

-- Shown while no helper is set; the pilot sets one on the Settings screen.
local UNSET_MESSAGE = 'Set the helper path on the goggles Settings screen'

local Link = {}
Link.__index = Link

local function check_args(source, name, args)
  for index = 1, #args do
    if type(args[index]) ~= 'string' then
      error(("config %s: %s[%d] must be a string"):format(source, name, index), 0)
    end
  end
end

local function validate_settings(settings)
  config.validate('data.input.goggles', settings, SCHEMA)
  for _, name in ipairs({ 'detect_args', 'install_args', 'stream_args' }) do
    check_args('data.input.goggles', name, settings[name])
  end
end

-- settings: a data/input/goggles.lua table. video: a function returning the
-- current width, height for the feed (the setup screen's video format).
-- runner: a process runner; encoder: a video encoder module. Both are optional
-- and the real ones are used when omitted.
function goggles_link.new(settings, video, runner, encoder)
  validate_settings(settings)
  return setmetatable({
    settings = settings,
    video = video,
    runner = runner or require 'src.bridge.process',
    encoder = encoder or require 'src.bridge.goggles_encoder',
    goggles = 'unknown',
    recorder = 'unknown',
    stream_handle = nil,
    feed = nil,
    message = settings.helper == '' and UNSET_MESSAGE or 'Ready',
  }, Link)
end

function Link:is_configured()
  return self.settings.helper ~= ''
end

-- Replaces the link's settings while the app runs, so a change on the Settings
-- screen takes effect without a restart. A stream that is running is stopped
-- and, when the new settings still name a helper, started again on them, so it
-- never carries on with stale settings. Changing the helper itself clears the
-- detect and recorder results, which belong to the old program. Returns true,
-- or false and a reason when a running stream could not be started again.
function Link:reconfigure(settings)
  validate_settings(settings)
  local helper_changed = settings.helper ~= self.settings.helper
  local was_streaming = self:is_streaming()
  if was_streaming then
    self:stop_stream()
  end
  self.settings = settings
  if helper_changed then
    self.goggles = 'unknown'
    self.recorder = 'unknown'
  end
  if was_streaming and settings.helper ~= '' then
    return self:start_stream()
  end
  self.message = settings.helper == '' and UNSET_MESSAGE or 'Ready'
  return true
end

-- Fills {tokens} in a command's arguments from the current video format and the
-- configured endpoint. Returns the full argv, the helper first.
function Link:command(args)
  local width, height = self.video()
  local values = {
    width = tostring(width),
    height = tostring(height),
    fps = tostring(self.settings.fps),
    bitrate = tostring(self.settings.bitrate_kbps),
    host = self.settings.host,
    port = tostring(self.settings.port),
  }
  local argv = { self.settings.helper }
  for index = 1, #args do
    argv[index + 1] = (args[index]:gsub('{(%w+)}', function(token)
      local value = values[token]
      if not value then
        error(("goggles: unknown token '{%s}' in a command"):format(token), 0)
      end
      return value
    end))
  end
  return argv
end

local function require_configured(self)
  if not self:is_configured() then
    self.message = 'No goggles helper configured'
    return false
  end
  return true
end

-- Asks the helper whether goggles are connected and ready. Returns 'ready',
-- 'absent' or 'unavailable'.
function Link:detect()
  if not require_configured(self) then
    return 'unavailable'
  end
  local ok, output = self.runner.run(self:command(self.settings.detect_args))
  self.goggles = ok and 'ready' or 'absent'
  self.message = ok and 'Goggles ready' or ('Goggles not found: ' .. self:first_line(output))
  return self.goggles
end

-- Runs the helper's recorder install on the goggles. Returns true on success;
-- on failure returns false and the helper's output, and leaves recorder 'failed'.
function Link:install_recorder()
  if not require_configured(self) then
    return false, self.message
  end
  self.recorder = 'installing'
  self.message = 'Installing recorder on the goggles...'
  local ok, output, code = self.runner.run(self:command(self.settings.install_args))
  if ok then
    self.recorder = 'installed'
    self.message = 'Recorder installed on the goggles'
    return true
  end
  self.recorder = 'failed'
  self.message = ('Recorder install failed (code %s): %s'):format(tostring(code), self:first_line(output))
  return false, output
end

-- Opens the encoder for the current video format and the configured endpoint.
-- Returns the feed that captures frames into it, or nil and a reason.
local function start_feed(self)
  local width, height = self.video()
  local settings = self.settings
  local stream, problem = self.encoder.start(
    width, height, settings.fps, settings.bitrate_kbps, settings.host, settings.port)
  if not stream then
    return nil, problem
  end
  return video_feed.new(stream, settings.fps)
end

local function stop_feed(self)
  if self.feed then
    self.feed:close()
    self.feed.stream:stop()
    self.feed = nil
  end
end

-- Starts forwarding the app's video to the goggles: opens the video encoder,
-- then starts the helper that forwards its stream. Returns true, or false and
-- a reason; on failure nothing is left running.
function Link:start_stream()
  if not require_configured(self) then
    return false, self.message
  end
  if self.stream_handle then
    return true
  end
  local feed, problem = start_feed(self)
  if not feed then
    self.message = 'Could not start the video encoder: ' .. tostring(problem)
    return false, problem
  end
  local handle, err = self.runner.spawn(self:command(self.settings.stream_args))
  if not handle then
    feed.stream:stop()
    self.message = 'Could not start the link: ' .. tostring(err)
    return false, err
  end
  self.feed = feed
  self.stream_handle = handle
  self.message = 'Link running'
  return true
end

function Link:stop_stream()
  stop_feed(self)
  if self.stream_handle then
    self.runner.stop(self.stream_handle)
    self.stream_handle = nil
    self.message = 'Link stopped'
  end
end

-- True while the streaming helper is still alive. Clears the handle, stops the
-- encoder and notes the exit if the helper has quit on its own (goggles
-- unplugged, for example).
function Link:is_streaming()
  if not self.stream_handle then
    return false
  end
  if self.runner.running(self.stream_handle) then
    return true
  end
  stop_feed(self)
  self.stream_handle = nil
  self.message = 'Link ended'
  return false
end

-- Offers the frame just drawn into `texture` (the FPV video target) to the
-- feed at time `now` in seconds. Returns true when a capture was started, in
-- which case the caller flushes its graphics work so the capture runs now.
-- The texture is only used during this call.
function Link:capture(texture, now)
  if not self.feed then
    return false
  end
  return self.feed:capture(texture, now)
end

-- Sends the captured frames that are ready to the encoder, and every so often
-- checks that the helper is still alive so a stream whose helper has quit (the
-- goggles unplugged, say) is torn down even in flight, where nothing reads the
-- status. Call once per update. Checking shells out, so it is throttled rather
-- than run every frame.
local POLLS_PER_STREAM_CHECK = 60

function Link:poll()
  if self.feed then
    self.feed:deliver()
  end
  if self.stream_handle then
    self.polls_since_check = (self.polls_since_check or 0) + 1
    if self.polls_since_check >= POLLS_PER_STREAM_CHECK then
      self.polls_since_check = 0
      self:is_streaming()
    end
  end
end

local function video_status(feed)
  if not feed then
    return nil
  end
  return {
    captured = feed.captured,
    delivered = feed.delivered,
    skipped = feed.skipped,
    problem = feed.problem,
  }
end

function Link:status()
  return {
    configured = self:is_configured(),
    goggles = self.goggles,
    recorder = self.recorder,
    stream = self:is_streaming() and 'streaming' or 'stopped',
    video = video_status(self.feed),
    message = self.message,
  }
end

-- Stops the link; call when the app shuts down.
function Link:close()
  self:stop_stream()
end

function Link:first_line(text)
  if type(text) ~= 'string' or text == '' then
    return '(no output)'
  end
  return (text:gsub('%s+$', ''):match('^[^\n]*'))
end

return goggles_link

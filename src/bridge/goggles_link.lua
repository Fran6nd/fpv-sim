-- Drives an external goggles link helper from the app (see data/input/goggles.lua).
--
-- This module contains no goggles-specific logic of its own: it builds command
-- lines from the configuration, runs the helper the pilot supplied, and tracks
-- what state the link is in. The helper does the work of preparing the goggles
-- and carrying the video; this only starts and stops it and reports progress.
--
-- All process work goes through a `runner` so the state machine is testable
-- without launching anything. The default runner (src/bridge/process.lua) runs
-- real programs; tests pass a fake one.
--
-- States (link:status() returns these):
--   configured   false when `helper` is empty; the link is unavailable
--   goggles      'unknown' | 'ready' | 'absent'   last detect() result
--   receiver     'unknown' | 'installing' | 'installed' | 'failed'
--   stream       'stopped' | 'streaming'
--   message      last human-readable line for the setup screen

local config = require 'src.util.config'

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

local Link = {}
Link.__index = Link

local function check_args(source, name, args)
  for index = 1, #args do
    if type(args[index]) ~= 'string' then
      error(("config %s: %s[%d] must be a string"):format(source, name, index), 0)
    end
  end
end

-- settings: a data/input/goggles.lua table. runner: a process runner (optional;
-- the real one is used when omitted). video: a function returning the current
-- width, height for the feed (the setup screen's video format).
function goggles_link.new(settings, video, runner)
  config.validate('data.input.goggles', settings, SCHEMA)
  for _, name in ipairs({ 'detect_args', 'install_args', 'stream_args' }) do
    check_args('data.input.goggles', name, settings[name])
  end
  return setmetatable({
    settings = settings,
    video = video,
    runner = runner or require 'src.bridge.process',
    goggles = 'unknown',
    receiver = 'unknown',
    stream_handle = nil,
    message = settings.helper == '' and 'Set the helper path in data/input/goggles.lua' or 'Ready',
  }, Link)
end

function Link:is_configured()
  return self.settings.helper ~= ''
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

-- Runs the helper's receiver install on the goggles. Returns true on success;
-- on failure returns false and the helper's output, and leaves receiver 'failed'.
function Link:install_receiver()
  if not require_configured(self) then
    return false, self.message
  end
  self.receiver = 'installing'
  self.message = 'Installing receiver on the goggles...'
  local ok, output, code = self.runner.run(self:command(self.settings.install_args))
  if ok then
    self.receiver = 'installed'
    self.message = 'Receiver installed on the goggles'
    return true
  end
  self.receiver = 'failed'
  self.message = ('Receiver install failed (code %s): %s'):format(tostring(code), self:first_line(output))
  return false, output
end

-- Starts forwarding the app's video to the goggles. The video source itself
-- (the encoded stream the helper reads) is produced elsewhere; this only starts
-- the helper. Returns true, or false and a reason.
function Link:start_stream()
  if not require_configured(self) then
    return false, self.message
  end
  if self.stream_handle then
    return true
  end
  local handle, err = self.runner.spawn(self:command(self.settings.stream_args))
  if not handle then
    self.message = 'Could not start the link: ' .. tostring(err)
    return false, err
  end
  self.stream_handle = handle
  self.message = 'Link running'
  return true
end

function Link:stop_stream()
  if self.stream_handle then
    self.runner.stop(self.stream_handle)
    self.stream_handle = nil
    self.message = 'Link stopped'
  end
end

-- True while the streaming helper is still alive. Clears the handle and notes
-- the exit if the helper has quit on its own (goggles unplugged, for example).
function Link:is_streaming()
  if not self.stream_handle then
    return false
  end
  if self.runner.running(self.stream_handle) then
    return true
  end
  self.stream_handle = nil
  self.message = 'Link ended'
  return false
end

function Link:status()
  return {
    configured = self:is_configured(),
    goggles = self.goggles,
    receiver = self.receiver,
    stream = self:is_streaming() and 'streaming' or 'stopped',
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

-- Downloads a document over HTTP(S) without stalling the frame: the request
-- runs on a worker thread through the engine's `http` plugin and the result is
-- picked up by polling.
--
--   local download = http_fetch.start(url)
--   local result = download:poll()      nil while the request is running, then
--                                       { body = text } or { problem = message }
--
-- A download cannot be cancelled; one that is no longer wanted is simply not
-- polled again, and its thread ends when the request does.

local http_fetch = {}

local HTTP_OK = 200

-- Runs on the worker thread. Reports the outcome as two messages: 'body' or
-- 'problem', then the text.
local WORKER = [[
  local url, channel_name = ...
  local channel = require('lovr.thread').getChannel(channel_name)

  local function download()
    -- The filesystem module installs the loader that finds engine plugins.
    require 'lovr.filesystem'
    local http = require 'http'
    local status, body = http.request(url)
    if not status then
      error(('the request failed (%s)'):format(tostring(body)), 0)
    end
    if status ~= ]] .. HTTP_OK .. [[ then
      error(('the server answered HTTP %d'):format(status), 0)
    end
    return body
  end

  local ok, result = pcall(download)
  channel:push(ok and 'body' or 'problem')
  channel:push(tostring(result))
]]

local Download = {}
Download.__index = Download

local started = 0

function http_fetch.start(url)
  if type(url) ~= 'string' or url == '' then
    error('http_fetch: a URL must be a non-empty string', 2)
  end
  started = started + 1
  local channel_name = ('http_fetch.%d'):format(started)
  local thread = lovr.thread.newThread(WORKER)
  thread:start(url, channel_name)
  return setmetatable({
    thread = thread,
    channel = lovr.thread.getChannel(channel_name),
    result = nil,
  }, Download)
end

function Download:poll()
  if self.result then
    return self.result
  end
  if self.channel:getCount() >= 2 then
    local kind, text = self.channel:pop(), self.channel:pop()
    self.result = { [kind] = text }
  elseif not self.thread:isRunning() and self.channel:getCount() == 0 then
    self.result = { problem = self.thread:getError() or 'the download stopped without a result' }
  end
  return self.result
end

return http_fetch

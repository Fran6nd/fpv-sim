-- Feeds the FPV video target to an encoder stream at a steady frame rate.
-- Client only.
--
-- Each captured frame is an asynchronous read of the target texture back to
-- memory: capture() starts one when a frame is due, deliver() hands the ones
-- that have finished to the encoder, oldest first. Nothing waits on the GPU.
--
-- Ownership: the texture stays with the video target (render/video.lua) and is
-- only used during capture(); this module keeps the readbacks it started and
-- releases each one once its frame is delivered or the feed is closed.

local video_feed = {}

-- A frame counts as due this early (as a fraction of the frame interval), so
-- display frames that arrive slightly ahead of schedule are not skipped.
local EARLY_FRACTION = 0.25
-- Readbacks allowed in flight; when the GPU falls this far behind, new frames
-- are skipped rather than queued.
local MAX_PENDING = 3
local PIXEL_FORMAT = 'rgba8'
local BYTES_PER_PIXEL = 4

local Pacer = {}
Pacer.__index = Pacer

-- Decides which display frames to capture so the feed averages `fps`.
function video_feed.pacer(fps)
  assert(type(fps) == 'number' and fps > 0, 'video feed: fps must be positive')
  return setmetatable({ interval = 1 / fps, next_time = nil }, Pacer)
end

-- True when a frame should be captured at time `now` (seconds, monotonic).
function Pacer:due(now)
  if not self.next_time then
    self.next_time = now
  end
  if now < self.next_time - self.interval * EARLY_FRACTION then
    return false
  end
  self.next_time = self.next_time + self.interval
  if self.next_time <= now then
    self.next_time = now + self.interval
  end
  return true
end

local Feed = {}
Feed.__index = Feed

-- stream: an encoder stream (src/bridge/goggles_encoder.lua) with its width
-- and height. fps: frames per second to capture.
function video_feed.new(stream, fps)
  return setmetatable({
    stream = stream,
    pacer = video_feed.pacer(fps),
    pending = {},
    captured = 0,
    delivered = 0,
    skipped = 0,
    problem = nil,
  }, Feed)
end

-- Starts reading the texture back when a frame is due. Returns true when a
-- readback was started; the caller should then flush the graphics work so the
-- read runs now rather than with the next frame.
function Feed:capture(texture, now)
  if not self.pacer:due(now) then
    return false
  end
  if #self.pending >= MAX_PENDING then
    self.skipped = self.skipped + 1
    return false
  end
  self.pending[#self.pending + 1] = { readback = texture:newReadback(), time = now }
  self.captured = self.captured + 1
  return true
end

local function push(self, entry)
  local image = entry.readback:getImage()
  local width, height = image:getDimensions()
  if image:getFormat() ~= PIXEL_FORMAT then
    self.problem = ("video target format '%s' is not %s"):format(image:getFormat(), PIXEL_FORMAT)
  elseif width ~= self.stream.width or height ~= self.stream.height then
    self.problem = ('video target is %dx%d, the stream is %dx%d'):format(
      width, height, self.stream.width, self.stream.height)
  elseif self.stream:push(image:getPointer(), width * BYTES_PER_PIXEL, entry.time) then
    self.delivered = self.delivered + 1
    self.problem = nil
    return
  else
    self.problem = 'the encoder rejected a frame'
  end
  self.skipped = self.skipped + 1
end

-- Hands every finished readback to the encoder, in capture order. Returns how
-- many frames were taken off the queue.
function Feed:deliver()
  local taken = 0
  while self.pending[1] and self.pending[1].readback:isComplete() do
    local entry = table.remove(self.pending, 1)
    push(self, entry)
    entry.readback:release()
    taken = taken + 1
  end
  return taken
end

-- Drops the frames still being read back.
function Feed:close()
  for index = #self.pending, 1, -1 do
    self.pending[index].readback:release()
    self.pending[index] = nil
  end
end

return video_feed

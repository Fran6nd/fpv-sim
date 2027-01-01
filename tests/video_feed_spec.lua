local video_feed = require 'src.bridge.video_feed'

-- Counts the frames a pacer accepts when offered display frames at a steady
-- rate for a number of seconds.
local function accepted(fps, display_rate, seconds)
  local pacer = video_feed.pacer(fps)
  local count = 0
  for frame = 0, display_rate * seconds - 1 do
    if pacer:due(frame / display_rate) then
      count = count + 1
    end
  end
  return count
end

local function fake_stream(width, height)
  local stream = { width = width, height = height, frames = {}, accept = true }
  function stream:push(pixels, stride, time)
    self.frames[#self.frames + 1] = { pixels = pixels, stride = stride, time = time }
    return self.accept
  end
  return stream
end

-- A texture whose readbacks finish only when the test says so.
local function fake_texture(width, height, format)
  local texture = { readbacks = {} }
  function texture:newReadback()
    local image = {}
    function image:getDimensions() return width, height end
    function image:getFormat() return format or 'rgba8' end
    function image:getPointer() return 'pointer' end
    local readback = { complete = false, released = false }
    function readback:isComplete() return self.complete end
    function readback:getImage() return image end
    function readback:release() self.released = true end
    self.readbacks[#self.readbacks + 1] = readback
    return readback
  end
  return texture
end

describe('video feed pacer', function()
  it('rejects a frame rate that is not positive', function()
    assert.has_error(function() video_feed.pacer(0) end)
    assert.has_error(function() video_feed.pacer('60') end)
  end)

  it('takes every frame when the display runs at the feed rate', function()
    assert.are.equal(120, accepted(60, 60, 2))
  end)

  it('takes every other frame from a display twice as fast', function()
    assert.are.equal(120, accepted(60, 120, 2))
  end)

  it('holds the feed rate on a display that is not a multiple of it', function()
    local count = accepted(60, 75, 4)
    assert.is_true(count >= 238 and count <= 242, 'got ' .. count)
    count = accepted(30, 144, 4)
    assert.is_true(count >= 119 and count <= 121, 'got ' .. count)
  end)

  it('takes every frame from a display slower than the feed rate', function()
    assert.are.equal(60, accepted(60, 30, 2))
  end)

  it('keeps every frame when display frames arrive slightly early or late', function()
    local pacer = video_feed.pacer(60)
    local jitter = { 0, 0.0015, -0.0015, 0.001, -0.001 }
    local count = 0
    for frame = 0, 119 do
      if pacer:due(frame / 60 + jitter[frame % #jitter + 1]) then
        count = count + 1
      end
    end
    assert.are.equal(120, count)
  end)

  it('resumes at once after a long stall, without a burst', function()
    local pacer = video_feed.pacer(60)
    assert.is_true(pacer:due(0))
    assert.is_true(pacer:due(5))
    assert.is_false(pacer:due(5.001))
    assert.is_true(pacer:due(5 + 1 / 60))
  end)
end)

describe('video feed', function()
  it('captures only when a frame is due', function()
    local feed = video_feed.new(fake_stream(64, 48), 60)
    local texture = fake_texture(64, 48)
    assert.is_true(feed:capture(texture, 0))
    assert.is_false(feed:capture(texture, 0.001))
    assert.is_true(feed:capture(texture, 1 / 60))
    assert.are.equal(2, #texture.readbacks)
    assert.are.equal(2, feed.captured)
  end)

  it('delivers finished frames in capture order with their capture time', function()
    local stream = fake_stream(64, 48)
    local feed = video_feed.new(stream, 60)
    local texture = fake_texture(64, 48)
    feed:capture(texture, 1.0)
    feed:capture(texture, 1.0 + 1 / 60)

    assert.are.equal(0, feed:deliver())
    -- The second finishing first must not overtake the first.
    texture.readbacks[2].complete = true
    assert.are.equal(0, feed:deliver())
    texture.readbacks[1].complete = true
    assert.are.equal(2, feed:deliver())

    assert.are.equal(2, #stream.frames)
    assert.are.equal(1.0, stream.frames[1].time)
    assert.are.equal('pointer', stream.frames[1].pixels)
    assert.are.equal(64 * 4, stream.frames[1].stride)
    assert.is_true(stream.frames[2].time > stream.frames[1].time)
    assert.is_true(texture.readbacks[1].released)
    assert.is_true(texture.readbacks[2].released)
    assert.are.equal(2, feed.delivered)
    assert.is_nil(feed.problem)
  end)

  it('skips new frames while too many are still being read back', function()
    local feed = video_feed.new(fake_stream(64, 48), 60)
    local texture = fake_texture(64, 48)
    for frame = 0, 5 do
      feed:capture(texture, frame / 60)
    end
    assert.are.equal(3, #texture.readbacks)
    assert.are.equal(3, feed.skipped)
  end)

  it('drops a frame whose size does not match the stream', function()
    local stream = fake_stream(64, 48)
    local feed = video_feed.new(stream, 60)
    local texture = fake_texture(128, 96)
    feed:capture(texture, 0)
    texture.readbacks[1].complete = true
    assert.are.equal(1, feed:deliver())
    assert.are.equal(0, #stream.frames)
    assert.are.equal(1, feed.skipped)
    assert.matches('128x96', feed.problem)
    assert.is_true(texture.readbacks[1].released)
  end)

  it('drops a frame in a pixel format the encoder does not take', function()
    local stream = fake_stream(64, 48)
    local feed = video_feed.new(stream, 60)
    local texture = fake_texture(64, 48, 'rgba16f')
    feed:capture(texture, 0)
    texture.readbacks[1].complete = true
    feed:deliver()
    assert.are.equal(0, #stream.frames)
    assert.matches('rgba16f', feed.problem)
  end)

  it('reports a frame the encoder rejects and clears the report on success', function()
    local stream = fake_stream(64, 48)
    local feed = video_feed.new(stream, 60)
    local texture = fake_texture(64, 48)
    stream.accept = false
    feed:capture(texture, 0)
    texture.readbacks[1].complete = true
    feed:deliver()
    assert.matches('rejected', feed.problem)
    assert.are.equal(0, feed.delivered)

    stream.accept = true
    feed:capture(texture, 1)
    texture.readbacks[2].complete = true
    feed:deliver()
    assert.is_nil(feed.problem)
    assert.are.equal(1, feed.delivered)
  end)

  it('releases the frames still in flight when closed', function()
    local feed = video_feed.new(fake_stream(64, 48), 60)
    local texture = fake_texture(64, 48)
    feed:capture(texture, 0)
    feed:capture(texture, 1)
    feed:close()
    assert.is_true(texture.readbacks[1].released)
    assert.is_true(texture.readbacks[2].released)
    assert.are.equal(0, feed:deliver())
  end)
end)

local goggles_link = require 'src.bridge.goggles_link'

-- A fake runner: scripted results for run(), a spawn that hands back a handle
-- that stays "running" until stopped, and a record of every command it saw.
local function fake_runner()
  local self = {
    commands = {},
    run_results = {},
    spawn_ok = true,
    handles = {},
  }
  function self.run(argv)
    self.commands[#self.commands + 1] = argv
    local result = table.remove(self.run_results, 1) or { ok = true, output = '', code = 0 }
    return result.ok, result.output, result.code
  end
  function self.spawn(argv)
    self.commands[#self.commands + 1] = argv
    if not self.spawn_ok then
      return nil, 'spawn refused'
    end
    local handle = { alive = true }
    self.handles[#self.handles + 1] = handle
    return handle
  end
  function self.running(handle)
    return handle.alive == true
  end
  function self.stop(handle)
    handle.alive = false
    return true
  end
  return self
end

-- A fake encoder: start() hands back a stream that records the frames pushed
-- to it, unless `problem` is set, in which case it refuses to start.
local function fake_encoder()
  local self = { started = {}, streams = {}, problem = nil }
  function self.start(width, height, fps, bitrate_kbps, host, port)
    if self.problem then
      return nil, self.problem
    end
    self.started[#self.started + 1] = {
      width = width, height = height, fps = fps, bitrate_kbps = bitrate_kbps, host = host, port = port,
    }
    local stream = { width = width, height = height, frames = {}, stopped = false }
    function stream:push(pixels, stride, time)
      self.frames[#self.frames + 1] = { pixels = pixels, stride = stride, time = time }
      return true
    end
    function stream:stop()
      self.stopped = true
    end
    self.streams[#self.streams + 1] = stream
    return stream
  end
  return self
end

-- A fake video target texture whose readbacks complete at once.
local function fake_texture(width, height)
  local texture = { readbacks = 0 }
  function texture:newReadback()
    self.readbacks = self.readbacks + 1
    local image = {}
    function image:getDimensions() return width, height end
    function image:getFormat() return 'rgba8' end
    function image:getPointer() return 'pixels' end
    local readback = {}
    function readback:isComplete() return true end
    function readback:getImage() return image end
    function readback:release() end
    return readback
  end
  return texture
end

local function settings(overrides)
  local s = {
    helper = '/opt/goggles/link',
    detect_args = { 'detect' },
    install_args = { 'install-recorder' },
    stream_args = { 'stream', '--size', '{width}x{height}', '--fps', '{fps}',
                    '--bitrate', '{bitrate}', '--source', '{host}:{port}' },
    host = '127.0.0.1',
    port = 8554,
    fps = 60,
    bitrate_kbps = 8000,
  }
  for key, value in pairs(overrides or {}) do s[key] = value end
  return s
end

local function video() return 1280, 720 end

describe('goggles link', function()
  it('validates its settings', function()
    assert.has_error(function() goggles_link.new({ helper = '/x' }, video, fake_runner(), fake_encoder()) end)
    assert.has_error(function()
      goggles_link.new(settings({ detect_args = { 1 } }), video, fake_runner(), fake_encoder())
    end)
  end)

  it('is unavailable until a helper is configured', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings({ helper = '' }), video, runner, fake_encoder())
    assert.is_false(link:is_configured())
    assert.are.equal('unavailable', link:detect())
    assert.is_false((link:install_recorder()))
    assert.is_false((link:start_stream()))
    assert.are.equal(0, #runner.commands)
    assert.matches('helper', link:status().message)
  end)

  it('builds commands from the helper path, video format and endpoint', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    link:start_stream()
    assert.are.same({
      '/opt/goggles/link', 'stream', '--size', '1280x720', '--fps', '60',
      '--bitrate', '8000', '--source', '127.0.0.1:8554',
    }, runner.commands[1])
  end)

  it('tears down a helper that has quit, from poll() alone', function()
    local runner = fake_runner()
    local encoder = fake_encoder()
    local link = goggles_link.new(settings(), video, runner, encoder)
    assert.is_true((link:start_stream()))
    -- The helper dies on its own, as when the goggles are unplugged.
    runner.handles[1].alive = false
    -- poll() does not check on every frame, so the first one leaves it be.
    link:poll()
    assert.is_not_nil(link.stream_handle)
    -- Within a bounded number of further polls it notices and stops the feed,
    -- without any status read.
    local polls = 1
    while link.stream_handle and polls < 200 do
      link:poll()
      polls = polls + 1
    end
    assert.is_nil(link.stream_handle)
    assert.is_true(encoder.streams[1].stopped)
  end)

  it('rejects an unknown token in a command', function()
    local link = goggles_link.new(settings({ detect_args = { '--bogus', '{nope}' } }), video, fake_runner(), fake_encoder())
    assert.has_error(function() link:detect() end)
  end)

  it('reports goggles ready or absent from detect', function()
    local runner = fake_runner()
    runner.run_results = { { ok = true, output = 'ok', code = 0 } }
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    assert.are.equal('ready', link:detect())
    assert.are.equal('ready', link:status().goggles)

    runner.run_results = { { ok = false, output = 'no device\nmore', code = 1 } }
    assert.are.equal('absent', link:detect())
    assert.matches('no device', link:status().message)
    assert.is_nil(link:status().message:find('\n'))
  end)

  it('installs the recorder and tracks the outcome', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    assert.are.equal('unknown', link:status().recorder)

    runner.run_results = { { ok = true, output = 'done', code = 0 } }
    assert.is_true((link:install_recorder()))
    assert.are.equal('installed', link:status().recorder)
    assert.are.same({ '/opt/goggles/link', 'install-recorder' }, runner.commands[1])
  end)

  it('surfaces the helper output when the install fails', function()
    local runner = fake_runner()
    runner.run_results = { { ok = false, output = 'root failed: locked\ntrace', code = 3 } }
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    local ok, output = link:install_recorder()
    assert.is_false(ok)
    assert.are.equal('root failed: locked\ntrace', output)
    assert.are.equal('failed', link:status().recorder)
    assert.matches('code 3', link:status().message)
    assert.matches('root failed: locked', link:status().message)
  end)

  it('starts and stops the streaming helper', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    assert.are.equal('stopped', link:status().stream)

    assert.is_true((link:start_stream()))
    assert.are.equal('streaming', link:status().stream)
    assert.are.equal('Link running', link.message)

    link:stop_stream()
    assert.are.equal('stopped', link:status().stream)
    assert.is_false(runner.handles[1].alive)
  end)

  it('does not start a second streaming helper while one runs', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    link:start_stream()
    link:start_stream()
    assert.are.equal(1, #runner.handles)
  end)

  it('notices when the streaming helper exits on its own', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    link:start_stream()
    runner.handles[1].alive = false
    assert.is_false(link:is_streaming())
    assert.are.equal('stopped', link:status().stream)
    assert.matches('ended', link.message)
  end)

  it('reports a spawn failure instead of claiming the link started', function()
    local runner = fake_runner()
    runner.spawn_ok = false
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    local ok, err = link:start_stream()
    assert.is_false(ok)
    assert.are.equal('spawn refused', err)
    assert.are.equal('stopped', link:status().stream)
  end)

  it('closes by stopping the stream', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    link:start_stream()
    link:close()
    assert.is_false(runner.handles[1].alive)
  end)

  it('uses the live video format for the command', function()
    local runner = fake_runner()
    local size = { w = 1920, h = 1080 }
    local link = goggles_link.new(settings(), function() return size.w, size.h end, runner, fake_encoder())
    link:start_stream()
    assert.are.equal('1920x1080', runner.commands[1][4])
  end)

  it('opens the encoder with the video format, rate and endpoint', function()
    local encoder = fake_encoder()
    local link = goggles_link.new(settings(), video, fake_runner(), encoder)
    assert.is_true((link:start_stream()))
    assert.are.same({
      width = 1280, height = 720, fps = 60, bitrate_kbps = 8000, host = '127.0.0.1', port = 8554,
    }, encoder.started[1])
  end)

  it('does not start the helper when the encoder cannot start', function()
    local runner, encoder = fake_runner(), fake_encoder()
    encoder.problem = 'no encoder here'
    local link = goggles_link.new(settings(), video, runner, encoder)
    local ok, reason = link:start_stream()
    assert.is_false(ok)
    assert.are.equal('no encoder here', reason)
    assert.are.equal(0, #runner.commands)
    assert.are.equal('stopped', link:status().stream)
    assert.matches('no encoder here', link:status().message)
  end)

  it('stops the encoder when the helper cannot start', function()
    local runner, encoder = fake_runner(), fake_encoder()
    runner.spawn_ok = false
    local link = goggles_link.new(settings(), video, runner, encoder)
    assert.is_false((link:start_stream()))
    assert.is_true(encoder.streams[1].stopped)
    assert.is_nil(link:status().video)
  end)

  it('feeds captured frames to the encoder while streaming', function()
    local encoder = fake_encoder()
    local link = goggles_link.new(settings(), video, fake_runner(), encoder)
    local texture = fake_texture(1280, 720)

    assert.is_false(link:capture(texture, 0))
    link:poll()
    assert.are.equal(0, texture.readbacks)

    link:start_stream()
    assert.is_true(link:capture(texture, 1.0))
    link:poll()
    local frames = encoder.streams[1].frames
    assert.are.equal(1, #frames)
    assert.are.same({ pixels = 'pixels', stride = 1280 * 4, time = 1.0 }, frames[1])
    assert.are.same({ captured = 1, delivered = 1, skipped = 0 }, link:status().video)
  end)

  it('stops the encoder with the stream', function()
    local encoder = fake_encoder()
    local link = goggles_link.new(settings(), video, fake_runner(), encoder)
    link:start_stream()
    link:stop_stream()
    assert.is_true(encoder.streams[1].stopped)
    assert.is_false(link:capture(fake_texture(1280, 720), 2.0))
    assert.is_nil(link:status().video)
  end)

  it('stops the encoder when the helper exits on its own', function()
    local runner, encoder = fake_runner(), fake_encoder()
    local link = goggles_link.new(settings(), video, runner, encoder)
    link:start_stream()
    runner.handles[1].alive = false
    assert.is_false(link:is_streaming())
    assert.is_true(encoder.streams[1].stopped)
  end)

  it('opens a new encoder at the new size after a restart', function()
    local encoder = fake_encoder()
    local size = { w = 1280, h = 720 }
    local link = goggles_link.new(settings(), function() return size.w, size.h end, fake_runner(), encoder)
    link:start_stream()
    link:stop_stream()
    size.w, size.h = 1920, 1080
    link:start_stream()
    assert.are.equal(1920, encoder.started[2].width)
    assert.are.equal(1080, encoder.started[2].height)
  end)

  it('accepts the shipped goggles configuration', function()
    assert.has_no.errors(function()
      goggles_link.new(require 'data.input.goggles', video, fake_runner(), fake_encoder())
    end)
  end)

  it('uses the new endpoint for the next command after reconfigure', function()
    local runner = fake_runner()
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    assert.is_true((link:reconfigure(settings({ host = 'box.test', port = 9000 }))))
    link:start_stream()
    local argv = runner.commands[1]
    assert.are.equal('box.test:9000', argv[#argv])
  end)

  it('validates the settings handed to reconfigure', function()
    local link = goggles_link.new(settings(), video, fake_runner(), fake_encoder())
    assert.has_error(function() link:reconfigure(settings({ port = 'nope' })) end)
    assert.has_error(function() link:reconfigure(settings({ detect_args = { 1 } })) end)
  end)

  it('restarts a running stream on the new settings', function()
    local runner, encoder = fake_runner(), fake_encoder()
    local link = goggles_link.new(settings(), video, runner, encoder)
    assert.is_true((link:start_stream()))
    assert.is_true((link:reconfigure(settings({ port = 9000 }))))
    assert.are.equal('streaming', link:status().stream)
    -- The first encoder and helper were stopped, and a second pair started on
    -- the new port, so nothing keeps running on the old settings.
    assert.is_true(encoder.streams[1].stopped)
    assert.are.equal(8554, encoder.started[1].port)
    assert.are.equal(9000, encoder.started[2].port)
    assert.is_false(runner.handles[1].alive)
    assert.is_true(runner.handles[2].alive)
  end)

  it('stops a running stream and stays unconfigured when the helper is cleared', function()
    local runner, encoder = fake_runner(), fake_encoder()
    local link = goggles_link.new(settings(), video, runner, encoder)
    link:start_stream()
    assert.is_true((link:reconfigure(settings({ helper = '' }))))
    assert.is_false(link:is_configured())
    assert.are.equal('stopped', link:status().stream)
    assert.is_true(encoder.streams[1].stopped)
    assert.is_false(runner.handles[1].alive)
    assert.are.equal(1, #runner.handles)
  end)

  it('reports when a running stream cannot restart on the new settings', function()
    local runner, encoder = fake_runner(), fake_encoder()
    local link = goggles_link.new(settings(), video, runner, encoder)
    link:start_stream()
    encoder.problem = 'no encoder here'
    local ok, reason = link:reconfigure(settings({ port = 9000 }))
    assert.is_false(ok)
    assert.are.equal('no encoder here', reason)
    assert.are.equal('stopped', link:status().stream)
  end)

  it('clears the detect and recorder results when the helper changes', function()
    local runner = fake_runner()
    runner.run_results = { { ok = true, output = 'ok' }, { ok = true, output = 'done' } }
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    assert.are.equal('ready', link:detect())
    assert.is_true((link:install_recorder()))
    link:reconfigure(settings({ helper = '/opt/other/link' }))
    assert.are.equal('unknown', link:status().goggles)
    assert.are.equal('unknown', link:status().recorder)
  end)

  it('keeps the detect and recorder results when only the endpoint changes', function()
    local runner = fake_runner()
    runner.run_results = { { ok = true, output = 'ok' }, { ok = true, output = 'done' } }
    local link = goggles_link.new(settings(), video, runner, fake_encoder())
    link:detect()
    link:install_recorder()
    link:reconfigure(settings({ port = 9000 }))
    assert.are.equal('ready', link:status().goggles)
    assert.are.equal('installed', link:status().recorder)
  end)
end)

describe('process runner', function()
  local process = require 'src.bridge.process'

  it('runs a program and captures its output and exit code', function()
    local ok, output, code = process.run({ 'printf', 'hello' })
    assert.is_true(ok)
    assert.are.equal('hello', output)
    assert.are.equal(0, code)
  end)

  it('reports a non-zero exit', function()
    local ok, _, code = process.run({ 'sh', '-c', 'exit 7' })
    assert.is_false(ok)
    assert.are.equal(7, code)
  end)

  it('merges standard error into the output', function()
    local ok, output = process.run({ 'sh', '-c', 'echo oops >&2; exit 1' })
    assert.is_false(ok)
    assert.matches('oops', output)
  end)

  it('passes arguments with spaces through untouched', function()
    local _, output = process.run({ 'printf', '%s', 'a b  c' })
    assert.are.equal('a b  c', output)
  end)

  it('spawns a background process, sees it running, and stops it', function()
    local handle = assert(process.spawn({ 'sleep', '30' }))
    assert.is_true(process.running(handle))
    assert.is_true(process.stop(handle))
    local stopped = false
    for _ = 1, 50 do
      if not process.running(handle) then stopped = true break end
      os.execute('sleep 0.02')
    end
    assert.is_true(stopped)
  end)

  it('reports a short-lived background process as finished', function()
    local handle = assert(process.spawn({ 'true' }))
    local finished = false
    for _ = 1, 50 do
      if not process.running(handle) then finished = true break end
      os.execute('sleep 0.02')
    end
    assert.is_true(finished)
  end)
end)

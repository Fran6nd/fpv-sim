local goggles_encoder = require 'src.bridge.goggles_encoder'

-- A stand-in for the native plugin: start() hands back a session that records
-- what it is given, or fails the way the plugin does when `refusal` is set.
local function fake_plugin(refusal)
  local plugin = { started = {}, sessions = {} }

  function plugin.backend()
    return 'fake'
  end

  function plugin.start(...)
    plugin.started[#plugin.started + 1] = { ... }
    if refusal then
      return nil, refusal
    end
    local session = { frames = {}, stopped = false }
    function session:push(pixels, stride, time)
      if self.stopped then
        return false
      end
      self.frames[#self.frames + 1] = { pixels = pixels, stride = stride, time = time }
      return true
    end
    function session:stats()
      return { frames_pushed = #self.frames, last_error = '' }
    end
    function session:stop()
      self.stopped = true
    end
    plugin.sessions[#plugin.sessions + 1] = session
    return session
  end

  return plugin
end

describe('goggles encoder binding', function()
  it('loads the plugin by name through the loader it is given', function()
    local plugin = fake_plugin()
    local asked
    local module, problem = goggles_encoder.open(function(name)
      asked = name
      return plugin
    end)
    assert.are.equal('goggles_encoder', asked)
    assert.are.equal(plugin, module)
    assert.is_nil(problem)
  end)

  it('reports an engine without the plugin instead of failing', function()
    local module, problem = goggles_encoder.open(function(name)
      error(("module '%s' not found:\n\tno plugin '%s.so'\n\tno file './%s.lua'"):format(name, name, name), 0)
    end)
    assert.is_nil(module)
    assert.are.equal(
      "the goggles encoder is not built into this engine: module 'goggles_encoder' not found", problem)
  end)

  it('rejects a module of that name that is not the encoder', function()
    for _, impostor in ipairs({ true, {}, { start = 'yes' } }) do
      local module, problem = goggles_encoder.open(function() return impostor end)
      assert.is_nil(module)
      assert.matches('is not the goggles encoder', problem)
    end
  end)

  it('cannot start a stream on a runtime without the plugin', function()
    local stream, problem = goggles_encoder.start(1280, 720, 60, 8000, '127.0.0.1', 8554)
    assert.is_nil(stream)
    assert.matches('not built into this engine', problem)
    local backend, backend_problem = goggles_encoder.backend()
    assert.is_nil(backend)
    assert.are.equal(problem, backend_problem)
  end)

  it('opens a stream with the format and endpoint it is given', function()
    local plugin = fake_plugin()
    local stream = goggles_encoder.start_with(plugin, 1280, 720, 60, 8000, '192.168.1.20', 8554)
    assert.are.same({ { 1280, 720, 60, 8000, '192.168.1.20', 8554 } }, plugin.started)
    assert.are.equal(1280, stream.width)
    assert.are.equal(720, stream.height)
  end)

  it('passes on why the plugin could not open a stream', function()
    local stream, problem = goggles_encoder.start_with(
      fake_plugin('no H.264 encoder here'), 1280, 720, 60, 8000, '127.0.0.1', 8554)
    assert.is_nil(stream)
    assert.are.equal('no H.264 encoder here', problem)
  end)

  it('hands frames, statistics and stop to the native session', function()
    local plugin = fake_plugin()
    local stream = goggles_encoder.start_with(plugin, 64, 48, 30, 1000, '127.0.0.1', 8554)
    local session = plugin.sessions[1]

    assert.is_true(stream:push('pixels', 256, 1.5))
    assert.are.same({ { pixels = 'pixels', stride = 256, time = 1.5 } }, session.frames)
    assert.are.equal(1, stream:stats().frames_pushed)

    stream:stop()
    assert.is_true(session.stopped)
    assert.is_false(stream:push('pixels', 256, 2.0))
  end)
end)

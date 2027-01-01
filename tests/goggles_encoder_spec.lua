local goggles_encoder = require 'src.bridge.goggles_encoder'

describe('goggles encoder binding', function()
  it('looks for the library next to the engine, then in the build output', function()
    assert.are.same({
      '/opt/fpv/bin/goggles_encoder.dylib',
      '/home/pilot/fpv_sim/build/client/bin/goggles_encoder.dylib',
    }, goggles_encoder.library_paths('OSX', '/opt/fpv/bin/lovr', '/home/pilot/fpv_sim'))
  end)

  it('names the library for each operating system', function()
    assert.are.same({ 'C:\\fpv\\bin/goggles_encoder.dll' },
      goggles_encoder.library_paths('Windows', 'C:\\fpv\\bin\\lovr.exe', nil))
    assert.are.same({ '/usr/lib/fpv/goggles_encoder.so' },
      goggles_encoder.library_paths('Linux', '/usr/lib/fpv/lovr', nil))
    assert.are.same({ '/usr/lib/fpv/goggles_encoder.so' },
      goggles_encoder.library_paths('BSD', '/usr/lib/fpv/lovr', nil))
  end)

  it('has nowhere to look when neither location is known', function()
    assert.are.same({}, goggles_encoder.library_paths('Linux', nil, nil))
    assert.are.same({}, goggles_encoder.library_paths('Linux', 'lovr', nil))
  end)

  it('reports a missing library instead of failing', function()
    local library, problem = goggles_encoder.open({})
    assert.is_nil(library)
    assert.matches('not found', problem)

    library, problem = goggles_encoder.open({ '/nonexistent/goggles_encoder.so' })
    assert.is_nil(library)
    assert.matches('could not be loaded', problem)
  end)

  it('cannot start a stream with no engine to locate the library', function()
    assert.is_nil(rawget(_G, 'lovr'))
    local stream, problem = goggles_encoder.start(1280, 720, 60, 8000, '127.0.0.1', 8554)
    assert.is_nil(stream)
    assert.matches('not found', problem)
  end)
end)

local goggles_settings = require 'src.util.goggles_settings'

-- A data/input/goggles.lua-shaped defaults table, with overrides for a test.
local function defaults(overrides)
  local d = {
    helper = '',
    detect_args = { 'detect' },
    install_args = { 'install-recorder' },
    stream_args = { 'stream', '--fps', '{fps}', '--source', '{host}:{port}' },
    host = '127.0.0.1',
    port = 8554,
    fps = 60,
    bitrate_kbps = 8000,
  }
  for key, value in pairs(overrides or {}) do
    d[key] = value
  end
  return d
end

describe('goggles settings store', function()
  it('starts from the defaults and reports the link disabled with no helper', function()
    local store = goggles_settings.new(defaults())
    assert.are.same(
      { helper = '', host = '127.0.0.1', port = 8554, fps = 60, bitrate_kbps = 8000 },
      store:snapshot())
    assert.is_true(store:disabled())
  end)

  it('carries the command templates through into the link settings', function()
    local d = defaults({ helper = '/opt/link', port = 9000 })
    local link = goggles_settings.new(d):link_settings()
    assert.are.equal('/opt/link', link.helper)
    assert.are.equal('127.0.0.1', link.host)
    assert.are.equal(9000, link.port)
    assert.are.equal(60, link.fps)
    assert.are.equal(8000, link.bitrate_kbps)
    assert.are.same({ 'detect' }, link.detect_args)
    assert.are.same({ 'install-recorder' }, link.install_args)
    assert.are.same({ 'stream', '--fps', '{fps}', '--source', '{host}:{port}' }, link.stream_args)
  end)

  it('sets the helper path, trims spaces around it, and empty disables the link', function()
    local store = goggles_settings.new(defaults())
    assert.is_true((store:set('helper', '  /opt/goggles/link  ')))
    assert.are.equal('/opt/goggles/link', store:snapshot().helper)
    assert.is_false(store:disabled())
    assert.is_true((store:set('helper', '')))
    assert.is_true(store:disabled())
  end)

  it('requires a non-empty host and keeps the old value when rejected', function()
    local store = goggles_settings.new(defaults())
    local ok, problem = store:set('host', '   ')
    assert.is_false(ok)
    assert.matches('Host', problem)
    assert.are.equal('127.0.0.1', store:snapshot().host)
    assert.is_true((store:set('host', 'box.test')))
    assert.are.equal('box.test', store:snapshot().host)
  end)

  it('takes a port only as a whole number from 1 to 65535', function()
    local store = goggles_settings.new(defaults())
    assert.is_true((store:set('port', '9000')))
    assert.are.equal(9000, store:snapshot().port)
    for _, bad in ipairs({ '0', '65536', '-1', '80.5', 'abc', '', '0x10' }) do
      local ok, problem = store:set('port', bad)
      assert.is_false(ok, 'accepted port ' .. bad)
      assert.matches('Port', problem)
    end
    assert.are.equal(9000, store:snapshot().port)
  end)

  it('takes fps and bitrate only as whole numbers in range', function()
    local store = goggles_settings.new(defaults())
    assert.is_true((store:set('fps', '30')))
    assert.is_false((store:set('fps', '0')))
    assert.is_false((store:set('fps', '1000')))
    assert.is_true((store:set('bitrate_kbps', '12000')))
    assert.is_false((store:set('bitrate_kbps', 'lots')))
    assert.are.equal(30, store:snapshot().fps)
    assert.are.equal(12000, store:snapshot().bitrate_kbps)
  end)

  it('errors on an unknown field', function()
    assert.has_error(function() goggles_settings.new(defaults()):set('nope', 'x') end)
  end)

  it('round-trips every field through its saved text', function()
    local first = goggles_settings.new(defaults())
    first:set('helper', '/opt/link')
    first:set('host', 'box.test')
    first:set('port', '9000')
    first:set('fps', '30')
    first:set('bitrate_kbps', '12000')
    local second = goggles_settings.new(defaults())
    assert.are.same({}, second:decode(first:encode()))
    assert.are.same(first:snapshot(), second:snapshot())
  end)

  it('keeps a helper path that has spaces through a save and load', function()
    local first = goggles_settings.new(defaults())
    first:set('helper', '/opt/my goggles/link')
    local second = goggles_settings.new(defaults())
    assert.are.same({}, second:decode(first:encode()))
    assert.are.equal('/opt/my goggles/link', second:snapshot().helper)
  end)

  it('reads an explicitly empty helper line back as disabled', function()
    local store = goggles_settings.new(defaults({ helper = '/x' }))
    assert.are.same({}, store:decode('helper=\n'))
    assert.are.equal('', store:snapshot().helper)
    assert.is_true(store:disabled())
  end)

  it('falls back to defaults on a partial, unknown or corrupt file and reports it', function()
    local store = goggles_settings.new(defaults())
    local problems = store:decode('helper=/opt/link\nport=99999\nmystery=1\nnot a line\nfps=30\n')
    assert.are.equal('/opt/link', store:snapshot().helper)
    assert.are.equal(30, store:snapshot().fps)
    assert.are.equal(8554, store:snapshot().port)
    assert.are.equal(3, #problems)
  end)

  it('rejects defaults that are missing, mistyped or out of range', function()
    assert.has_error(function() goggles_settings.new('not a table') end)
    assert.has_error(function() goggles_settings.new(defaults({ port = 'nope' })) end)
    assert.has_error(function() goggles_settings.new(defaults({ port = 99999 })) end)
    assert.has_error(function() goggles_settings.new(defaults({ detect_args = 'x' })) end)
    assert.has_error(function()
      local d = defaults()
      d.host = nil
      goggles_settings.new(d)
    end)
  end)

  it('accepts the shipped goggles configuration', function()
    assert.has_no.errors(function() goggles_settings.new(require 'data.input.goggles') end)
    local link = goggles_settings.new(require 'data.input.goggles'):link_settings()
    assert.is_string(link.helper)
    assert.is_string(link.host)
    assert.is_number(link.port)
    assert.is_number(link.fps)
    assert.is_number(link.bitrate_kbps)
    assert.is_table(link.stream_args)
  end)
end)

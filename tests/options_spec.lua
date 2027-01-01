local options = require 'src.util.options'
local setup_menu = require 'src.util.setup_menu'

local function definitions()
  return {
    { key = 'format', label = 'Format', default = 'b', choices = {
      { id = 'a', label = 'A', width = 1 }, { id = 'b', label = 'B', width = 2 }, { id = 'c', label = 'C', width = 3 },
    } },
    { key = 'osd', label = 'OSD', default = 'on', choices = {
      { id = 'on', label = 'On' }, { id = 'off', label = 'Off' },
    } },
  }
end

describe('options', function()
  it('starts on the defaults and exposes the whole choice', function()
    local o = options.new(definitions())
    assert.are.equal(2, o:choice('format').width)
    assert.are.equal('on', o:choice('osd').id)
  end)

  it('cycles in both directions with wrap-around', function()
    local o = options.new(definitions())
    assert.are.equal('c', o:cycle('format', 1).id)
    assert.are.equal('a', o:cycle('format', 1).id)
    assert.are.equal('c', o:cycle('format', -1).id)
  end)

  it('sets by choice id and rejects unknown ids and keys', function()
    local o = options.new(definitions())
    o:set('format', 'a')
    assert.are.equal('a', o:choice('format').id)
    assert.has_error(function() o:set('format', 'zzz') end)
    assert.has_error(function() o:choice('nope') end)
    assert.has_error(function() o:cycle('nope', 1) end)
  end)

  it('round-trips through its saved text', function()
    local first = options.new(definitions())
    first:set('format', 'c')
    first:set('osd', 'off')
    local second = options.new(definitions())
    assert.are.same({}, second:decode(first:encode()))
    assert.are.equal('c', second:choice('format').id)
    assert.are.equal('off', second:choice('osd').id)
  end)

  it('keeps going past stale or broken saved lines and reports them', function()
    local o = options.new(definitions())
    local problems = o:decode('format=zzz\nremoved_option=1\nnot a line\nosd=off\n')
    assert.are.equal(3, #problems)
    assert.are.equal('b', o:choice('format').id)
    assert.are.equal('off', o:choice('osd').id)
  end)

  it('rejects malformed definitions', function()
    local function broken(change)
      local list = definitions()
      change(list)
      return function() options.new(list) end
    end
    assert.has_error(broken(function(list) list[1].default = 'zzz' end))
    assert.has_error(broken(function(list) list[1].choices = {} end))
    assert.has_error(broken(function(list) list[1].key = 'has space' end))
    assert.has_error(broken(function(list) list[2].key = 'format' end))
    assert.has_error(broken(function(list) list[1].choices[1].label = nil end))
  end)

  it('accepts the shipped option definitions, and they carry what the app reads', function()
    local o = options.new(require 'data.options')
    assert.is_number(o:choice('video_format').width)
    assert.is_number(o:choice('video_format').height)
    assert.is_number(o:choice('fov').degrees)
    assert.is_number(o:choice('tilt').degrees)
    assert.is_boolean(o:choice('osd').enabled)
    assert.is_string(o:choice('vehicle').kind)
  end)
end)

describe('setup_menu', function()
  local function lines_of(menu)
    local lines = {}
    menu:each_line(function(text) lines[#lines + 1] = text end)
    return lines
  end

  it('ignores keys while closed', function()
    local o = options.new(definitions())
    local menu = setup_menu.new(o)
    assert.is_nil(menu:key('right'))
    assert.are.equal('b', o:choice('format').id)
  end)

  it('reports closing so the caller can save', function()
    local menu = setup_menu.new(options.new(definitions()))
    assert.is_false(menu:toggle())
    assert.is_true(menu.open)
    assert.is_true(menu:toggle())
  end)

  it('moves the cursor with wrap-around and changes the highlighted option', function()
    local o = options.new(definitions())
    local menu = setup_menu.new(o)
    menu:toggle()
    assert.are.equal('format', menu:key('right'))
    assert.are.equal('c', o:choice('format').id)
    assert.is_nil(menu:key('down'))
    assert.are.equal('osd', menu:key('left'))
    assert.are.equal('off', o:choice('osd').id)
    menu:key('down')
    assert.are.equal(1, menu.cursor)
    menu:key('up')
    assert.are.equal(2, menu.cursor)
  end)

  it('lists every option with its current choice and marks the cursor', function()
    local menu = setup_menu.new(options.new(definitions()))
    menu:toggle()
    local text = table.concat(lines_of(menu), '\n')
    assert.matches('> Format:  < B >', text, 1, true)
    assert.matches('  OSD:  < On >', text, 1, true)
  end)
end)

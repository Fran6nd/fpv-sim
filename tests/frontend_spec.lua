local datagrams = require 'tests.support.datagrams'
local discovery = require 'src.net.discovery'
local frontend = require 'src.ui.frontend'
local options = require 'src.util.options'

local VERSION = '2027.03.14.2'
local LIST_URL = 'https://lists.test/servers.json'

local LIST = [[{
  "version": "2027.03.14.5",
  "servers": [
    { "name": "Same day", "host": "a.test", "port": 47420, "region": "eu", "players": 3, "max_players": 16,
      "mode": "race", "map": "hills", "version": "2027.03.14.0" },
    { "name": "Yesterday", "host": "b.test", "port": 5000, "players": 0, "max_players": 8,
      "mode": "delivery", "map": "open field", "version": "2027.03.13.4" },
    { "name": "Tomorrow", "host": "c.test", "port": 47420, "players": 8, "max_players": 8,
      "mode": "race", "map": "hills", "version": "2027.03.15.0" },
    { "name": "Packed", "host": "d.test", "port": 47420, "players": 8, "max_players": 8,
      "mode": "race", "map": "hills", "version": "2027.03.14.1" }
  ]
}]]

local DRONES = {
  { kind = 'avata2', choice = 'avata2', label = 'DJI Avata 2', mass = 0.377, top_speed = 27, climb_rate = 20, hover = 0.44 },
  { kind = 'quad5', choice = 'quad5', label = '5-inch freestyle', mass = 0.65, top_speed = 42, climb_rate = 33, hover = 0.32 },
}
local MODES = {
  { id = 'delivery', choice = 'delivery', label = 'Parcel delivery', map = 'open field', vehicles = 3 },
  { id = 'race', choice = 'race', label = 'Gate race', map = 'hills', vehicles = 2 },
}

-- A frontend on the main menu with scripted network access. `net` collects
-- what the frontend asked of the network and holds what it gets back.
local function new_frontend(overrides)
  local net = { fetched = {}, result = nil, scans = 0, network = datagrams.network(), scan_problem = nil }
  local pilot_options = options.new(require 'data.options')
  local settings = {
    app = { name = 'FPV SIM', tagline = 'tagline' },
    version = VERSION,
    options = pilot_options,
    drones = DRONES,
    modes = MODES,
    maps = { { name = 'hills', file = 'assets/maps/hills.vxl', choice = 'hills', label = 'Hills' } },
    default_port = 47420,
    list = { url = LIST_URL, refresh_interval = 60 },
    fetch = function(url)
      net.fetched[#net.fetched + 1] = url
      return { poll = function() return net.result end }
    end,
    scan = function()
      net.scans = net.scans + 1
      if net.scan_problem then
        return nil, net.scan_problem
      end
      net.socket = datagrams.socket(net.network, '192.168.1.5', 50000 + net.scans)
      return discovery.scanner({ socket = net.socket, port = 47421, interval = 1, expiry = 3.5 })
    end,
    splash = false,
  }
  for key, value in pairs(overrides or {}) do
    settings[key] = value
  end
  return frontend.new(settings), net, pilot_options
end

local function press(f, ...)
  for _, key in ipairs({ ... }) do
    f:key(key)
  end
end

local function requests(f)
  local taken = {}
  local request = f:take_request()
  while request do
    taken[#taken + 1] = request
    request = f:take_request()
  end
  return taken
end

local function labels(view)
  local found = {}
  for index, row in ipairs(view.rows) do
    found[index] = row.label
  end
  return found
end

describe('frontend', function()
  describe('splash screen', function()
    it('shows the name, tagline and version, fading in and out', function()
      local f = new_frontend({ splash = true })
      assert.are.equal('splash', f:screen())
      local view = f:view()
      assert.are.equal('splash', view.kind)
      assert.are.equal('FPV SIM', view.name)
      assert.are.equal('tagline', view.tagline)
      assert.are.equal(VERSION, view.version)
      assert.are.equal(0, view.fade)
      f:update(0.3)
      local rising = f:view().fade
      assert.is_true(rising > 0 and rising < 1)
      f:update(1)
      assert.are.equal(1, f:view().fade)
      f:update(1.9)
      local falling = f:view().fade
      assert.is_true(falling > 0 and falling < 1)
    end)

    it('moves on to the main menu by itself', function()
      local f = new_frontend({ splash = true })
      for _ = 1, 40 do
        f:update(0.1)
      end
      assert.are.equal('main', f:screen())
    end)

    it('moves on at any key, and escape there does not quit', function()
      local f = new_frontend({ splash = true })
      f:key('escape')
      assert.are.equal('main', f:screen())
      assert.are.same({}, requests(f))
    end)
  end)

  describe('main menu', function()
    it('offers solo, multiplayer, drone, level, options and quit', function()
      local f = new_frontend()
      local view = f:view()
      assert.are.equal('list', view.kind)
      assert.are.same({ 'Solo', 'Multiplayer', 'Drone', 'Level', 'Options', 'Quit' }, labels(view))
      assert.are.equal(1, view.cursor)
      assert.are.equal(VERSION, view.version)
    end)

    it('wraps the cursor', function()
      local f = new_frontend()
      press(f, 'up')
      assert.are.equal(6, f:view().cursor)
      press(f, 'down', 'down')
      assert.are.equal(2, f:view().cursor)
    end)

    it('starts a solo flight with the chosen mode and drone', function()
      local f = new_frontend()
      press(f, 'return')
      assert.are.same({ { type = 'solo', mode = 'race', vehicle = 'quad5' } }, requests(f))
    end)

    it('quits from the Quit row and on escape', function()
      local f = new_frontend()
      press(f, 'up', 'return')
      assert.are.same({ { type = 'quit' } }, requests(f))
      press(f, 'escape')
      assert.are.same({ { type = 'quit' } }, requests(f))
    end)
  end)

  describe('drone picker', function()
    it('lists the drones with their figures and marks the current one', function()
      local f = new_frontend()
      press(f, 'down', 'down', 'return')
      assert.are.equal('drone', f:screen())
      local view = f:view()
      assert.are.same({ 'DJI Avata 2', '5-inch freestyle' }, labels(view))
      assert.are.equal(2, view.cursor)
      assert.is_true(view.rows[2].marked)
      assert.is_falsy(view.rows[1].marked)
      assert.matches('97 km/h', view.rows[1].detail, 1, true)
      assert.matches('climb 20 m/s', view.rows[1].detail, 1, true)
      assert.matches('44%', view.rows[1].detail, 1, true)
      assert.matches('377 g', view.rows[1].detail, 1, true)
    end)

    it('remembers the pick and flies it', function()
      local f, _, pilot_options = new_frontend()
      press(f, 'down', 'down', 'return', 'up', 'return')
      assert.are.equal('main', f:screen())
      assert.are.equal('avata2', pilot_options:choice('vehicle').kind)
      assert.are.same({ { type = 'save_options' } }, requests(f))
      assert.are.equal('DJI Avata 2', f:view().rows[3].detail)
      press(f, 'up', 'up', 'return')
      assert.are.same({ { type = 'solo', mode = 'race', vehicle = 'avata2' } }, requests(f))
    end)

    it('leaves the pick alone on escape', function()
      local f, _, pilot_options = new_frontend()
      press(f, 'down', 'down', 'return', 'up', 'escape')
      assert.are.equal('main', f:screen())
      assert.are.equal('quad5', pilot_options:choice('vehicle').kind)
      assert.are.same({}, requests(f))
    end)
  end)

  describe('level picker', function()
    it('lists the modes with their own maps', function()
      local f = new_frontend()
      press(f, 'down', 'down', 'down', 'return')
      assert.are.equal('level', f:screen())
      local view = f:view()
      assert.are.same({ 'Parcel delivery', 'Gate race' }, labels(view))
      assert.is_true(view.rows[2].marked)
      assert.matches('own map: hills', view.rows[2].detail, 1, true)
      assert.matches('own map: open field', view.rows[1].detail, 1, true)
      assert.matches('Flying on: hills', view.status.text, 1, true)
    end)

    it('asks for the map once the mode is picked', function()
      local f, _, pilot_options = new_frontend()
      press(f, 'down', 'down', 'down', 'return', 'up', 'return')
      assert.are.equal('map', f:screen())
      assert.are.equal('delivery', pilot_options:choice('mode').mode)
      local view = f:view()
      assert.are.equal('MAP FOR PARCEL DELIVERY', view.title)
      assert.are.same({ "The mode's own", 'Hills' }, labels(view))
      assert.are.equal('open field', view.rows[1].detail)
      assert.are.equal('assets/maps/hills.vxl', view.rows[2].detail)
      assert.is_true(view.rows[1].marked)
      assert.is_false(view.rows[2].marked)
      assert.are.equal(1, view.cursor)
    end)

    it("remembers the mode, keeps the mode's own map and flies it", function()
      local f, _, pilot_options = new_frontend()
      press(f, 'down', 'down', 'down', 'return', 'up', 'return', 'return')
      assert.are.equal('main', f:screen())
      assert.are.equal('delivery', pilot_options:choice('mode').mode)
      assert.is_nil(pilot_options:choice('map').map)
      assert.are.same({ { type = 'save_options' }, { type = 'save_options' } }, requests(f))
      assert.are.equal('Parcel delivery on open field', f:view().rows[4].detail)
      press(f, 'up', 'up', 'up', 'return')
      assert.are.same({ { type = 'solo', mode = 'delivery', vehicle = 'quad5' } }, requests(f))
    end)

    it('remembers a picked map and flies the mode on it', function()
      local f, _, pilot_options = new_frontend()
      press(f, 'down', 'down', 'down', 'return', 'up', 'return', 'down', 'return')
      assert.are.equal('main', f:screen())
      assert.are.equal('hills', pilot_options:choice('map').map)
      assert.are.same({ { type = 'save_options' }, { type = 'save_options' } }, requests(f))
      local view = f:view()
      assert.are.equal('Parcel delivery on Hills, 5-inch freestyle', view.rows[1].detail)
      assert.are.equal('Parcel delivery on Hills', view.rows[4].detail)
      press(f, 'up', 'up', 'up', 'return')
      assert.are.same({ { type = 'solo', mode = 'delivery', vehicle = 'quad5', map = 'hills' } }, requests(f))
    end)

    it('opens the map picker on the map picked before and lets it be dropped', function()
      local f, _, pilot_options = new_frontend()
      pilot_options:set('map', 'hills')
      press(f, 'down', 'down', 'down', 'return', 'return')
      assert.are.equal('map', f:screen())
      assert.are.equal(2, f:view().cursor)
      assert.is_true(f:view().rows[2].marked)
      press(f, 'up', 'return')
      assert.is_nil(pilot_options:choice('map').map)
      assert.are.equal('main', f:screen())
    end)

    it('steps back from the map picker to the modes without changing the map', function()
      local f, _, pilot_options = new_frontend()
      press(f, 'down', 'down', 'down', 'return', 'return', 'down', 'escape')
      assert.are.equal('level', f:screen())
      assert.is_nil(pilot_options:choice('map').map)
    end)

    it('says so when no map is installed', function()
      local f = new_frontend({ maps = {} })
      press(f, 'down', 'down', 'down', 'return', 'return')
      assert.are.same({ "The mode's own" }, labels(f:view()))
      assert.matches('No voxel maps are installed', f:view().status.text, 1, true)
    end)

    it('refuses to start with a picked map the catalogue lacks', function()
      local pilot_options = options.new(require 'data.options')
      pilot_options:set('map', 'hills')
      assert.has_error(function() new_frontend({ options = pilot_options, maps = {} }) end)
    end)
  end)

  describe('options', function()
    it('shows every pilot option with its current choice', function()
      local f, _, pilot_options = new_frontend()
      press(f, 'up', 'up', 'return')
      assert.are.equal('options', f:screen())
      local view = f:view()
      assert.are.equal(#pilot_options.definitions, #view.rows)
      assert.are.equal(pilot_options.definitions[1].label, view.rows[1].label)
      assert.matches(pilot_options:choice(pilot_options.definitions[1].key).label, view.rows[1].detail, 1, true)
    end)

    it('changes the highlighted option, reports it, and saves on the way out', function()
      local f, _, pilot_options = new_frontend()
      press(f, 'up', 'up', 'return')
      local position
      for index, definition in ipairs(pilot_options.definitions) do
        if definition.key == 'video_format' then
          position = index
        end
      end
      for _ = 2, position do
        press(f, 'down')
      end
      assert.are.equal(position, f:view().cursor)
      press(f, 'right')
      assert.are.equal('1080p', pilot_options:choice('video_format').id)
      assert.are.same({ { type = 'option_changed', key = 'video_format' } }, requests(f))
      press(f, 'escape')
      assert.are.equal('main', f:screen())
      assert.are.same({ { type = 'save_options' } }, requests(f))
    end)
  end)

  describe('multiplayer', function()
    local function open_multiplayer(overrides)
      local f, net, pilot_options = new_frontend(overrides)
      press(f, 'down', 'return')
      return f, net, pilot_options
    end

    it('offers the server list, LAN games and direct connect', function()
      local f = open_multiplayer()
      assert.are.equal('multiplayer', f:screen())
      assert.are.same({ 'Server list', 'LAN games', 'Direct connect' }, labels(f:view()))
      press(f, 'escape')
      assert.are.equal('main', f:screen())
    end)

    describe('server list', function()
      it('downloads the list from the configured address and shows progress', function()
        local f, net = open_multiplayer()
        press(f, 'return')
        assert.are.equal('servers', f:screen())
        assert.are.same({ LIST_URL }, net.fetched)
        f:update(0.1)
        local view = f:view()
        assert.are.equal(0, #view.rows)
        assert.matches('Downloading', view.status.text, 1, true)
      end)

      it('lists the servers and rates each against this client', function()
        local f, net = open_multiplayer()
        press(f, 'return')
        net.result = { body = LIST }
        f:update(0.1)
        local view = f:view()
        assert.are.same({ 'Same day', 'Yesterday', 'Tomorrow', 'Packed' }, labels(view))
        assert.matches('4 servers', view.status.text, 1, true)
        assert.matches('2027.03.14.5', view.status.text, 1, true)
        assert.is_nil(view.rows[1].tone)
        assert.matches('race on hills', view.rows[1].detail, 1, true)
        assert.matches('3/16', view.rows[1].detail, 1, true)
        assert.matches('eu', view.rows[1].detail, 1, true)
        assert.are.equal('warn', view.rows[2].tone)
        assert.matches('older build', view.rows[2].detail, 1, true)
        assert.are.equal('warn', view.rows[3].tone)
        assert.matches('newer build', view.rows[3].detail, 1, true)
        assert.are.equal('dim', view.rows[4].tone)
        assert.matches('full', view.rows[4].detail, 1, true)
      end)

      it('joins the highlighted server', function()
        local f, net = open_multiplayer()
        press(f, 'return')
        net.result = { body = LIST }
        f:update(0.1)
        press(f, 'down', 'return')
        assert.are.same({ { type = 'join', address = 'b.test:5000', name = 'Yesterday' } }, requests(f))
      end)

      it('shows a failed download as an error and retries on enter', function()
        local f, net = open_multiplayer()
        press(f, 'return')
        net.result = { problem = 'the request failed (no route)' }
        f:update(0.1)
        local view = f:view()
        assert.are.equal('error', view.status.tone)
        assert.matches(LIST_URL, view.status.text, 1, true)
        assert.matches('no route', view.status.text, 1, true)
        assert.are.equal(0, #view.rows)
        assert.matches('retry', view.footer, 1, true)

        net.result = nil
        press(f, 'return')
        assert.are.equal(2, #net.fetched)
        assert.are.same({}, requests(f))
        net.result = { body = LIST }
        f:update(0.1)
        assert.are.equal(4, #f:view().rows)
        assert.are.equal('dim', f:view().status.tone)
      end)

      it('shows an unusable document as an error, never as an empty list', function()
        for _, body in ipairs({ 'not json', '{"version": "1", "servers": []}', '{"version": "2027.03.14.5"}' }) do
          local f, net = open_multiplayer()
          press(f, 'return')
          net.result = { body = body }
          f:update(0.1)
          local view = f:view()
          assert.are.equal('error', view.status.tone)
          assert.matches('unusable', view.status.text, 1, true)
          assert.are.equal(0, #view.rows)
        end
      end)

      it('says so when the list names no servers', function()
        local f, net = open_multiplayer()
        press(f, 'return')
        net.result = { body = '{"version": "2027.03.14.5", "servers": []}' }
        f:update(0.1)
        assert.are.equal('warn', f:view().status.tone)
        assert.matches('no servers', f:view().status.text, 1, true)
        press(f, 'return')
        assert.are.same({}, requests(f))
      end)

      it('refreshes on r and by itself after the refresh interval', function()
        local f, net = open_multiplayer()
        press(f, 'return')
        net.result = { body = LIST }
        f:update(0.1)
        press(f, 'r')
        assert.are.equal(2, #net.fetched)
        f:update(0.1)
        f:update(59)
        assert.are.equal(2, #net.fetched)
        f:update(2)
        assert.are.equal(3, #net.fetched)
      end)

      it('drops the old list when a refresh fails', function()
        local f, net = open_multiplayer()
        press(f, 'return')
        net.result = { body = LIST }
        f:update(0.1)
        press(f, 'r')
        net.result = { problem = 'the server answered HTTP 503' }
        f:update(0.1)
        assert.are.equal(0, #f:view().rows)
        assert.are.equal('error', f:view().status.tone)
      end)
    end)

    describe('LAN games', function()
      local function open_lan(overrides)
        local f, net = open_multiplayer(overrides)
        press(f, 'down', 'return')
        return f, net
      end

      local function add_server(net, host, name, release)
        return discovery.responder({
          socket = datagrams.socket(net.network, host, 47421),
          info = function()
            return { name = name, port = 47420, mode = 'race', map = 'hills', players = 1, max_players = 4,
              version = release or VERSION }
          end,
        })
      end

      it('searches while open and lists the servers that answer', function()
        local f, net = open_lan()
        assert.are.equal('lan', f:screen())
        local garage = add_server(net, '192.168.1.20', 'Garage')
        f:update(0.1)
        assert.matches('Searching', f:view().status.text, 1, true)
        garage:poll()
        f:update(0.1)
        local view = f:view()
        assert.are.same({ 'Garage' }, labels(view))
        assert.matches('192.168.1.20:47420', view.rows[1].detail, 1, true)
        assert.matches('1/4', view.rows[1].detail, 1, true)
        assert.is_nil(view.rows[1].tone)
        press(f, 'return')
        assert.are.same({ { type = 'join', address = '192.168.1.20:47420', name = 'Garage' } }, requests(f))
      end)

      it('flags a server whose version differs or cannot be read', function()
        local f, net = open_lan()
        local old = add_server(net, '192.168.1.20', 'Old', '2027.03.01.0')
        local odd = add_server(net, '192.168.1.21', 'Odd', 'homebrew')
        f:update(0.1)
        old:poll()
        odd:poll()
        f:update(0.1)
        local view = f:view()
        assert.matches('older build', view.rows[1].detail, 1, true)
        assert.matches('unknown build', view.rows[2].detail, 1, true)
        assert.are.equal('warn', view.rows[2].tone)
      end)

      it('closes its socket when the player leaves the screen', function()
        local f, net = open_lan()
        press(f, 'escape')
        assert.are.equal('multiplayer', f:screen())
        assert.is_true(net.socket.closed)
      end)

      it('closes its socket when a flight starts', function()
        local f, net = open_lan()
        f:suspend()
        assert.are.equal('multiplayer', f:screen())
        assert.is_true(net.socket.closed)
      end)

      it('says why when discovery is unavailable', function()
        local f, net = open_multiplayer()
        net.scan_problem = "this engine build has no 'udp' module"
        press(f, 'down', 'return')
        f:update(0.1)
        local view = f:view()
        assert.are.equal('error', view.status.tone)
        assert.matches('LAN discovery is unavailable', view.status.text, 1, true)
        assert.matches("no 'udp' module", view.status.text, 1, true)
        press(f, 'return', 'escape')
        assert.are.equal('multiplayer', f:screen())
        assert.are.same({}, requests(f))
      end)

      it('shows why a probe could not be sent', function()
        local f, net = open_lan()
        net.socket.failing = 'network is unreachable'
        f:update(0.1)
        assert.are.equal('error', f:view().status.tone)
        assert.matches('network is unreachable', f:view().status.text, 1, true)
      end)
    end)

    describe('direct connect', function()
      local function open_direct()
        local f = open_multiplayer()
        press(f, 'up', 'return')
        return f
      end

      it('takes a typed address and joins it', function()
        local f = open_direct()
        assert.are.equal('direct', f:screen())
        f:text('play.example.org')
        assert.are.equal('play.example.org', f:view().field.text)
        press(f, 'return')
        assert.are.same(
          { { type = 'join', address = 'play.example.org:47420', name = 'play.example.org:47420' } }, requests(f))
      end)

      it('keeps a port that was typed, and edits with backspace', function()
        local f = open_direct()
        f:text('10.0.0.2:50001')
        press(f, 'backspace')
        assert.are.equal('10.0.0.2:5000', f:view().field.text)
        press(f, 'kpenter')
        assert.are.equal('10.0.0.2:5000', requests(f)[1].address)
      end)

      it('drops characters no address contains and stops at its length limit', function()
        local f = open_direct()
        f:text('my host/..')
        assert.are.equal('myhost..', f:view().field.text)
        f:text(('a'):rep(200))
        assert.are.equal(64, #f:view().field.text)
      end)

      it('explains a bad address instead of joining', function()
        local f = open_direct()
        press(f, 'return')
        assert.are.equal('error', f:view().notice.tone)
        f:text('host:99999')
        assert.is_not_nil(f:view().notice)
        press(f, 'return')
        assert.matches('99999', f:view().notice.text, 1, true)
        assert.are.same({}, requests(f))
        press(f, 'escape')
        assert.are.equal('multiplayer', f:screen())
        assert.is_nil(f:view().notice)
      end)

      it('ignores typed text on every other screen', function()
        local f = open_multiplayer()
        f:text('abc')
        press(f, 'up', 'return')
        assert.are.equal('', f:view().field.text)
      end)
    end)

    it('shows what the app reports, until the next key', function()
      local f = open_multiplayer()
      f:notify('error', 'Left Garage: server is full')
      assert.are.same({ tone = 'error', text = 'Left Garage: server is full' }, f:view().notice)
      press(f, 'down')
      assert.is_nil(f:view().notice)
    end)
  end)

  describe('long lists', function()
    it('scroll so the cursor stays in the window', function()
      local many = {}
      for index = 1, 30 do
        many[index] = ('{"name": "S%02d", "host": "h%d.test", "port": 47420, "players": 0, "max_players": 8, ' ..
          '"mode": "race", "map": "hills", "version": "2027.03.14.0"}'):format(index, index)
      end
      local f, net = new_frontend()
      press(f, 'down', 'return', 'return')
      net.result = { body = '{"version": "2027.03.14.5", "servers": [' .. table.concat(many, ',') .. ']}' }
      f:update(0.1)
      local view = f:view()
      assert.are.equal(1, view.first)
      assert.are.equal(9, view.last)
      for _ = 1, 14 do
        press(f, 'down')
      end
      view = f:view()
      assert.are.equal(15, view.cursor)
      assert.is_true(view.first <= 15 and view.last >= 15)
      assert.are.equal(9, view.last - view.first + 1)
      press(f, 'up')
      for _ = 1, 16 do
        press(f, 'down')
      end
      view = f:view()
      assert.are.equal(30, view.cursor)
      assert.are.equal(30, view.last)
      assert.are.equal(22, view.first)
    end)
  end)

  it('refuses to start without what it needs', function()
    assert.has_error(function() new_frontend({ drones = {} }) end)
    assert.has_error(function() new_frontend({ modes = {} }) end)
    assert.has_error(function() new_frontend({ version = false }) end)
    assert.has_error(function() new_frontend({ fetch = false }) end)
    assert.has_error(function() new_frontend({ drones = { DRONES[1] } }) end)
  end)
end)

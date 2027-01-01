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

  describe('goggles', function()
    -- Scripted goggles controls: `link` is the state the controls report and
    -- change, `calls` the order they were used in.
    local function new_link(overrides)
      local link = {
        configured = true,
        goggles = 'unknown',
        recorder = 'unknown',
        stream = 'stopped',
        video = nil,
        message = 'Ready',
        detects = 'ready',
        installs = true,
        starts = true,
        calls = {},
        values = { helper = '', host = '127.0.0.1', port = 8554, fps = 60, bitrate_kbps = 8000 },
      }
      for key, value in pairs(overrides or {}) do
        link[key] = value
      end
      local function called(name)
        link.calls[#link.calls + 1] = name
      end
      local controls = {
        configured = function() return link.configured end,
        status = function()
          return {
            goggles = link.goggles,
            recorder = link.recorder,
            stream = link.stream,
            video = link.video,
            message = link.message,
          }
        end,
        detect = function()
          called('detect')
          link.goggles = link.detects
          link.message = link.detects == 'ready' and 'Goggles ready' or 'Goggles not found: no device'
          return link.detects
        end,
        install_recorder = function()
          called('install_recorder')
          link.recorder = link.installs and 'installed' or 'failed'
          link.message = link.installs and 'Recorder installed on the goggles' or 'Recorder install failed (code 3): busy'
          if link.installs then
            return true
          end
          return false, 'busy'
        end,
        start = function()
          called('start')
          if not link.starts then
            link.message = 'Could not start the link: no encoder'
            return false, 'no encoder'
          end
          link.stream = 'streaming'
          link.message = 'Link running'
          return true
        end,
        stop = function()
          called('stop')
          link.stream = 'stopped'
          link.message = 'Link stopped'
        end,
        settings = function()
          local snapshot = {}
          for key, value in pairs(link.values) do
            snapshot[key] = value
          end
          return snapshot
        end,
        -- Mimics the settings store just enough to drive the screen: a helper or
        -- host string is taken (empty host refused), the numbers must be whole.
        apply = function(key, text)
          called('apply:' .. key)
          if key == 'helper' then
            link.values.helper = text
            link.configured = text ~= ''
            return true
          elseif key == 'host' then
            if text == '' then
              return false, 'Host must not be empty'
            end
            link.values.host = text
            return true
          end
          local number = tonumber(text)
          if not number or number % 1 ~= 0 then
            return false, key .. ' must be a whole number'
          end
          link.values[key] = number
          return true
        end,
      }
      return controls, link
    end

    -- A frontend on the Goggles screen.
    local function on_goggles_screen(overrides)
      local controls, link = new_link(overrides)
      local f = new_frontend({ goggles = controls })
      press(f, 'down', 'down', 'down', 'down', 'return')
      assert.are.equal('goggles', f:screen())
      return f, link
    end

    -- A frontend on the goggles Settings screen. Settings is the fourth goggles
    -- row, so it is reached with three downs from Detect and then enter.
    local function on_settings_screen(overrides)
      local f, link = on_goggles_screen(overrides)
      press(f, 'down', 'down', 'down', 'return')
      assert.are.equal('goggles_settings', f:screen())
      return f, link
    end

    local function made_call(link, name)
      for _, call in ipairs(link.calls) do
        if call == name then
          return true
        end
      end
      return false
    end

    it('adds a Goggles row to the main menu when the app has a link', function()
      local f = new_frontend({ goggles = new_link() })
      local view = f:view()
      assert.are.same({ 'Solo', 'Multiplayer', 'Drone', 'Level', 'Goggles', 'Options', 'Quit' }, labels(view))
      assert.are.equal('detect, install the recorder, stream', view.rows[5].detail)
      press(f, 'up', 'return')
      assert.are.same({ { type = 'quit' } }, requests(f))
    end)

    it('summarises the link on the main menu', function()
      local controls, link = new_link({ configured = false })
      local f = new_frontend({ goggles = controls })
      assert.are.equal('not set up', f:view().rows[5].detail)
      link.configured, link.stream = true, 'streaming'
      f:update(0.3)
      assert.are.equal('streaming', f:view().rows[5].detail)
    end)

    it('shows the link state and its actions', function()
      local f = on_goggles_screen()
      local view = f:view()
      assert.are.equal('GOGGLES', view.title)
      assert.are.same(
        { 'Detect goggles', 'Install recorder on goggles', 'Start stream', 'Settings', 'Back' }, labels(view))
      assert.are.equal('not checked yet', view.rows[1].detail)
      assert.are.equal('not installed in this session', view.rows[2].detail)
      assert.are.equal('stopped', view.rows[3].detail)
      assert.are.equal('helper path and stream endpoint', view.rows[4].detail)
      assert.are.same({ tone = 'dim', text = 'Ready' }, view.status)
      assert.is_nil(view.rows[1].tone)
      assert.is_nil(view.rows[4].tone)
    end)

    it('says so and disables the actions when no helper is set', function()
      local f, link = on_goggles_screen({ configured = false })
      local view = f:view()
      assert.are.equal('warn', view.status.tone)
      assert.is_truthy(view.status.text:find('Settings', 1, true))
      for row = 1, 3 do
        assert.are.equal('dim', view.rows[row].tone)
        assert.are.equal('unavailable', view.rows[row].detail)
      end
      -- Settings stays available (it is where a helper is set) and so does Back.
      assert.is_nil(view.rows[4].tone)
      assert.are.equal('set the helper path to enable the link', view.rows[4].detail)
      assert.is_nil(view.rows[5].tone)
      for _ = 1, 3 do
        press(f, 'return')
        f:update(0.1)
        f:update(0.1)
        local notice = f:view().notice
        assert.are.equal('warn', notice.tone)
        assert.is_truthy(notice.text:find('Settings', 1, true))
        press(f, 'down')
        assert.is_nil(f:view().notice)
      end
      assert.are.same({}, link.calls)
      assert.are.equal('goggles', f:screen())
    end)

    it('detects the goggles after a frame that says it is looking', function()
      local f, link = on_goggles_screen()
      press(f, 'return')
      f:update(0.1)
      assert.are.same({}, link.calls)
      assert.are.same({ tone = 'dim', text = 'Looking for goggles...' }, f:view().status)
      f:update(0.1)
      assert.are.same({ 'detect' }, link.calls)
      local view = f:view()
      assert.are.equal('ready', view.rows[1].detail)
      assert.are.same({ tone = 'dim', text = 'Goggles ready' }, view.status)
      f:update(0.1)
      assert.are.same({ 'detect' }, link.calls)
    end)

    it('reports goggles that are not found as an error', function()
      local f = on_goggles_screen({ detects = 'absent' })
      press(f, 'return')
      f:update(0.1)
      f:update(0.1)
      local view = f:view()
      assert.are.equal('not found', view.rows[1].detail)
      assert.are.same({ tone = 'error', text = 'Goggles not found: no device' }, view.status)
    end)

    it('installs the recorder, showing it as installing meanwhile', function()
      local f, link = on_goggles_screen()
      press(f, 'down', 'return')
      f:update(0.1)
      local view = f:view()
      assert.are.equal('installing...', view.rows[2].detail)
      assert.are.same({ tone = 'dim', text = 'Installing the recorder on the goggles...' }, view.status)
      assert.are.same({}, link.calls)
      f:update(0.1)
      assert.are.same({ 'install_recorder' }, link.calls)
      view = f:view()
      assert.are.equal('installed', view.rows[2].detail)
      assert.are.same({ tone = 'dim', text = 'Recorder installed on the goggles' }, view.status)
    end)

    it('reports a failed install', function()
      local f = on_goggles_screen({ installs = false })
      press(f, 'down', 'return')
      f:update(0.1)
      f:update(0.1)
      local view = f:view()
      assert.are.equal('failed', view.rows[2].detail)
      assert.are.same({ tone = 'error', text = 'Recorder install failed (code 3): busy' }, view.status)
    end)

    it('ignores keys while a step is about to run', function()
      local f, link = on_goggles_screen()
      press(f, 'return', 'down', 'return', 'escape')
      assert.are.equal('goggles', f:screen())
      f:update(0.1)
      f:update(0.1)
      assert.are.same({ 'detect' }, link.calls)
      assert.are.equal(1, f:view().cursor)
    end)

    it('starts and stops the stream from one row', function()
      local f, link = on_goggles_screen()
      press(f, 'down', 'down', 'return')
      assert.are.same({ 'start' }, link.calls)
      local view = f:view()
      assert.are.equal('Stop stream', view.rows[3].label)
      assert.are.equal('streaming', view.rows[3].detail)
      assert.are.same({ tone = 'dim', text = 'Link running' }, view.status)
      press(f, 'return')
      assert.are.same({ 'start', 'stop' }, link.calls)
      view = f:view()
      assert.are.equal('Start stream', view.rows[3].label)
      assert.are.equal('stopped', view.rows[3].detail)
      assert.are.same({ tone = 'dim', text = 'Link stopped' }, view.status)
    end)

    it('reports a stream that does not start', function()
      local f = on_goggles_screen({ starts = false })
      press(f, 'down', 'down', 'return')
      local view = f:view()
      assert.are.equal('Start stream', view.rows[3].label)
      assert.are.same({ tone = 'error', text = 'Could not start the link: no encoder' }, view.status)
    end)

    it('follows the link as it changes on its own', function()
      local f, link = on_goggles_screen({ stream = 'streaming', message = 'Link running' })
      link.video = { captured = 12, delivered = 10, skipped = 2 }
      f:update(0.1)
      assert.are.equal('streaming', f:view().rows[3].detail)
      f:update(0.2)
      local view = f:view()
      assert.are.equal('Stop stream', view.rows[3].label)
      assert.are.equal('streaming    10 frames sent, 2 skipped', view.rows[3].detail)
      assert.is_nil(view.rows[3].tone)
      link.video.problem = 'encoder stalled'
      f:update(0.3)
      view = f:view()
      assert.are.equal('streaming    10 frames sent, 2 skipped    encoder stalled', view.rows[3].detail)
      assert.are.equal('warn', view.rows[3].tone)
      link.stream, link.video, link.message = 'stopped', nil, 'Link ended'
      f:update(0.3)
      view = f:view()
      assert.are.equal('Start stream', view.rows[3].label)
      assert.are.same({ tone = 'dim', text = 'Link ended' }, view.status)
    end)

    it('goes back from the Back row and on escape', function()
      local f, link = on_goggles_screen()
      press(f, 'up', 'return')
      assert.are.equal('main', f:screen())
      press(f, 'return', 'escape')
      assert.are.equal('main', f:screen())
      assert.are.same({}, link.calls)
      assert.are.same({}, requests(f))
    end)

    it('refuses controls that are incomplete', function()
      local controls = new_link()
      controls.install_recorder = nil
      assert.has_error(function() new_frontend({ goggles = controls }) end)
      assert.has_error(function() new_frontend({ goggles = true }) end)
    end)

    describe('settings screen', function()
      local CONFIGURED = {
        configured = true,
        values = { helper = '/opt/link', host = '127.0.0.1', port = 8554, fps = 60, bitrate_kbps = 8000 },
      }

      it('opens from the goggles screen even with no helper set', function()
        local f = on_settings_screen({ configured = false })
        local view = f:view()
        assert.are.equal('GOGGLES SETTINGS', view.title)
        assert.are.same(
          { 'Helper path', 'Host', 'Port', 'FPS', 'Bitrate (kbps)', 'Back' }, labels(view))
        assert.are.equal('not set - link disabled', view.rows[1].detail)
        assert.are.equal('127.0.0.1', view.rows[2].detail)
        assert.are.equal('8554', view.rows[3].detail)
        assert.are.equal('60', view.rows[4].detail)
        assert.are.equal('8000', view.rows[5].detail)
        assert.are.equal('warn', view.status.tone)
      end)

      it('edits the port through a text field and saves the new value', function()
        local f, link = on_settings_screen({ configured = false })
        press(f, 'down', 'down', 'return')
        local view = f:view()
        assert.are.equal('Port', view.field.label)
        assert.are.equal('8554', view.field.text)
        press(f, 'backspace', 'backspace', 'backspace', 'backspace')
        f:text('9000')
        assert.are.equal('9000', f:view().field.text)
        press(f, 'return')
        view = f:view()
        assert.is_nil(view.field)
        assert.are.equal('9000', view.rows[3].detail)
        assert.are.equal(9000, link.values.port)
        assert.is_true(made_call(link, 'apply:port'))
      end)

      it('refuses a number it cannot read and keeps editing with an error', function()
        local f, link = on_settings_screen({ configured = false })
        press(f, 'down', 'down', 'return')
        press(f, 'backspace', 'backspace', 'backspace', 'backspace')
        f:text('abc')
        press(f, 'return')
        local view = f:view()
        assert.is_not_nil(view.field)
        assert.are.equal('error', view.notice.tone)
        assert.matches('whole number', view.notice.text)
        assert.are.equal(8554, link.values.port)
      end)

      it('takes the host as free text, spaces and letters and all', function()
        local f, link = on_settings_screen({ configured = false })
        press(f, 'down', 'return')
        assert.are.equal('Host', f:view().field.label)
        for _ = 1, #'127.0.0.1' do
          press(f, 'backspace')
        end
        f:text('my box.test')
        press(f, 'return')
        assert.are.equal('my box.test', link.values.host)
        assert.are.equal('my box.test', f:view().rows[2].detail)
      end)

      it('refuses an empty host', function()
        local f, link = on_settings_screen({ configured = false })
        press(f, 'down', 'return')
        for _ = 1, #'127.0.0.1' do
          press(f, 'backspace')
        end
        press(f, 'return')
        assert.are.equal('error', f:view().notice.tone)
        assert.matches('Host', f:view().notice.text)
        assert.are.equal('127.0.0.1', link.values.host)
      end)

      it('sets the helper path and the link turns configured', function()
        local f, link = on_settings_screen({ configured = false })
        press(f, 'return')
        assert.are.equal('Helper path', f:view().field.label)
        assert.are.equal('', f:view().field.text)
        f:text('/opt/goggles/link')
        press(f, 'return')
        assert.is_true(link.configured)
        assert.are.equal('/opt/goggles/link', link.values.helper)
        assert.are.equal('/opt/goggles/link', f:view().rows[1].detail)
        assert.are.equal('dim', f:view().status.tone)
        press(f, 'escape')
        assert.are.equal('goggles', f:screen())
        local view = f:view()
        assert.is_nil(view.rows[1].tone)
        assert.are.equal('not checked yet', view.rows[1].detail)
      end)

      it('clears the helper path and the link is disabled again', function()
        local f, link = on_settings_screen(CONFIGURED)
        assert.are.equal('/opt/link', f:view().rows[1].detail)
        press(f, 'return')
        for _ = 1, #'/opt/link' do
          press(f, 'backspace')
        end
        assert.are.equal('', f:view().field.text)
        press(f, 'return')
        assert.is_false(link.configured)
        assert.are.equal('not set - link disabled', f:view().rows[1].detail)
        assert.are.equal('warn', f:view().status.tone)
      end)

      it('cancels an edit with escape, leaving the value untouched', function()
        local f, link = on_settings_screen({ configured = false })
        press(f, 'down', 'down', 'return')
        f:text('99')
        assert.are.equal('855499', f:view().field.text)
        press(f, 'escape')
        assert.is_nil(f:view().field)
        assert.are.equal(8554, link.values.port)
        assert.are.equal('8554', f:view().rows[3].detail)
        assert.is_false(made_call(link, 'apply:port'))
      end)

      it('leaves the screen from the Back row and on escape', function()
        local f = on_settings_screen({ configured = false })
        press(f, 'up', 'return')
        assert.are.equal('goggles', f:screen())
        press(f, 'return')
        assert.are.equal('goggles_settings', f:screen())
        press(f, 'escape')
        assert.are.equal('goggles', f:screen())
      end)

      it('shows the tail of a long helper path while editing', function()
        local f = on_settings_screen({ configured = false })
        press(f, 'return')
        f:text('/very/long/' .. ('deep/'):rep(20) .. 'helper')
        local shown = f:view().field.text
        assert.is_true(#shown <= 30)
        assert.are.equal('...', shown:sub(1, 3))
        assert.is_truthy(shown:find('helper', 1, true))
      end)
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

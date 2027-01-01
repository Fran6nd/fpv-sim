-- A mode that names a voxel map in its data: the session, the client and the
-- mode context all get the terrain, and the simulation collides with it.

local client = require 'src.net.client'
local loopback = require 'tests.support.loopback'
local log = require 'src.util.log'
local server = require 'src.net.server'
local session = require 'src.sim.session'
local settings = require 'tests.support.settings'
local terrain = require 'src.sim.terrain'
local world = require 'src.sim.world'

-- The shipped demo map with half-metre voxels, centred on the world origin,
-- its lowest level on the flat ground. Its central field is at map z 56, which
-- this placement puts 4 m up.
local MAP = { file = 'assets/maps/hills.vxl', voxel_size = 0.5, origin = { x = -128, y = 32, z = -128 } }
local FIELD_HEIGHT = 4
local SPAWN_X, SPAWN_Z = 10, 10

-- Height above the surface at which the mode below spawns a pilot: a drop the
-- vehicle takes without crashing.
local SPAWN_DROP = 1.5

-- A mode that puts each pilot above the field, or at `spawn_at` when given,
-- registered under the module names the mode loader looks for.
local function install_mode(map, spawn_at)
  package.loaded['src.modes.field'] = {
    id = 'field',
    load = function(ctx) ctx.scratch.terrain_at_load = ctx.world.terrain end,
    step = function() end,
    on_event = function(ctx, event)
      if event.type == 'player_joined' then
        if spawn_at then
          ctx.spawn(event.vehicle, spawn_at.x, spawn_at.y, spawn_at.z, 0, event.player)
        else
          ctx.spawn(event.vehicle, SPAWN_X, ctx.ground_height(SPAWN_X, SPAWN_Z) + SPAWN_DROP, SPAWN_Z, 0, event.player)
        end
      elseif event.type == 'crash' then
        ctx.scratch.crashes = (ctx.scratch.crashes or 0) + 1
      end
    end,
    finished = function(ctx) return ctx.scratch.done == true, {} end,
  }
  package.loaded['data.modes.field'] = { vehicles = { 'quad5' }, map = map }
end

local function uninstall_mode()
  package.loaded['src.modes.field'] = nil
  package.loaded['data.modes.field'] = nil
end

describe('a mode with a map', function()
  after_each(uninstall_mode)

  describe('in a session', function()
    it('loads the terrain and gives it to the world and the mode', function()
      install_mode(MAP)
      local s = session.new({ mode = 'field', settings = settings.with() })
      assert.is_table(s.world.terrain)
      assert.are.equal(MAP.file, s.world.terrain.file)
      assert.are.equal(s.world.terrain, s.ctx.world.terrain)
      assert.are.equal(s.world.terrain, s.ctx.scratch.terrain_at_load)
      assert.are.equal(0.5, s.world.terrain.voxel_size)
    end)

    it('tells the mode how high the ground is', function()
      install_mode(MAP)
      local s = session.new({ mode = 'field', settings = settings.with() })
      assert.are.equal(FIELD_HEIGHT, s.ctx.ground_height(SPAWN_X, SPAWN_Z))
      -- Beside the map there is only the flat ground.
      assert.are.equal(0, s.ctx.ground_height(1000, 0))
      -- On the lintel of an arch (map 256, 222, top face at map z 38).
      assert.are.equal(32 - 38 * 0.5, s.ctx.ground_height(0.25, -16.75))
      assert.are.equal(FIELD_HEIGHT, terrain.height(s.world.terrain, 0.25, -16.75, 10))
    end)

    it('lands vehicles on the terrain', function()
      install_mode(MAP)
      local s = session.new({ mode = 'field', settings = settings.with() })
      local player = session.add_player(s, 'ann')
      local vehicle = world.vehicle_of(s.world, player)
      assert.are.equal(FIELD_HEIGHT + SPAWN_DROP, vehicle.body.py)
      for _ = 1, 360 do session.step(s) end
      assert.is_near(FIELD_HEIGHT + vehicle.radius, vehicle.body.py, 1e-4)
      assert.is_nil(s.ctx.scratch.crashes)
    end)

    it('reports a crash into the terrain to the mode', function()
      install_mode(MAP)
      local s = session.new({ mode = 'field', settings = settings.with() })
      local player = session.add_player(s, 'ann')
      local vehicle = world.vehicle_of(s.world, player)
      -- Fly level into a leg of the arch at map x 264..265, y 221..223.
      world.place(vehicle, 0, FIELD_HEIGHT + 2, -16.75, 0)
      vehicle.body.vx = 25
      for _ = 1, 60 do session.step(s) end
      assert.are.equal(1, s.ctx.scratch.crashes)
      assert.is_true(vehicle.body.px < 4)
    end)

    it('keeps the terrain when the mode starts over', function()
      install_mode(MAP)
      local s = session.new({ mode = 'field', settings = settings.with({ restart_delay = 0.05 }) })
      local first_world, first_terrain = s.world, s.world.terrain
      s.ctx.scratch.done = true
      local restarted = false
      for _ = 1, 20 do
        restarted = restarted or session.step(s) == 'restarted'
      end
      assert.is_true(restarted)
      assert.are_not.equal(first_world, s.world)
      assert.are.equal(first_terrain, s.world.terrain)
      assert.are.equal(first_terrain, s.ctx.world.terrain)
      assert.are.equal(FIELD_HEIGHT, s.ctx.ground_height(SPAWN_X, SPAWN_Z))
    end)

    it('runs the same with or without a map entry for modes that have none', function()
      install_mode(nil)
      local s = session.new({ mode = 'field', settings = settings.with() })
      assert.is_nil(s.world.terrain)
      assert.are.equal(0, s.ctx.ground_height(SPAWN_X, SPAWN_Z))
    end)

    describe('refuses', function()
      local function refuses(map, expected)
        install_mode(map)
        local ok, problem = pcall(session.new, { mode = 'field', settings = settings.with() })
        assert.is_false(ok)
        assert.is_truthy(tostring(problem):find(expected, 1, true),
          ("error '%s' does not mention '%s'"):format(tostring(problem), expected))
        assert.is_truthy(tostring(problem):find('data.modes.field', 1, true))
      end

      it('a map file that does not exist', function()
        refuses({ file = 'assets/maps/nowhere.vxl', voxel_size = 1, origin = { x = 0, y = 0, z = 0 } },
          'assets/maps/nowhere.vxl')
      end)

      it('a file that is not a map', function()
        refuses({ file = 'tests/fixtures/cube.kv6', voxel_size = 1, origin = { x = 0, y = 0, z = 0 } }, 'truncated')
      end)

      it('a map entry with missing or mistyped fields', function()
        refuses({ file = MAP.file, origin = MAP.origin }, 'map.voxel_size')
        refuses({ file = MAP.file, voxel_size = 1, origin = { 0, 32, 0 } }, 'map.origin.')
        refuses({ voxel_size = 1, origin = MAP.origin }, 'map.file')
        refuses('assets/maps/hills.vxl', 'expected a table')
        refuses({ file = MAP.file, voxel_size = 0, origin = MAP.origin }, 'voxel_size')
      end)
    end)
  end)

  describe('over the network', function()
    local game_settings, host, link

    setup(function() log.set_level('error') end)
    teardown(function() log.set_level('info') end)

    local function start()
      game_settings = settings.with({ max_players = 2 })
      local server_end, client_end = loopback.pair()
      link = { server_end = server_end, client_end = client_end }
      host = server.new({
        session = session.new({ mode = 'field', settings = game_settings }),
        transport = server_end,
        settings = game_settings,
      })
      return client.new({ transport = client_end, name = 'ann', vehicle = 'quad5', settings = game_settings })
    end

    local function run(c, ticks, input)
      input = input or { 0, 0, 0, 0 }
      for _ = 1, ticks do
        c:poll(1 / game_settings.tick_rate)
        c:tick(input[1], input[2], input[3], input[4])
        host:poll()
        host:tick()
      end
      c:poll(0)
    end

    it('gives the client the same terrain as the server', function()
      install_mode(MAP)
      local c = start()
      run(c, 6)
      assert.are.equal('joined', c.status)
      assert.is_table(c.world.terrain)
      assert.are.equal(MAP.file, c.world.terrain.file)
      assert.are.equal(c.world.terrain, c.ctx.world.terrain)
      assert.are.equal(FIELD_HEIGHT, c.ctx.ground_height(SPAWN_X, SPAWN_Z))
      assert.are_not.equal(host.session.world.terrain, c.world.terrain)
    end)

    it('predicts the landing on the terrain the server simulates', function()
      install_mode(MAP)
      local c = start()
      run(c, 6)
      run(c, 360)
      local mine = world.vehicle_of(c.world, c.player)
      local theirs = world.vehicle_of(host.session.world, c.player)
      assert.is_near(FIELD_HEIGHT + theirs.radius, theirs.body.py, 1e-4)
      assert.is_near(theirs.body.py, mine.body.py, 1e-3)
    end)

    it('predicts bumping into an overhang of the map', function()
      -- Under the lintel of the arch at map 256, 222: its underside is at map
      -- z 42, 11 m up with this placement. Full throttle straight into it.
      local underside = 32 - 42 * 0.5
      install_mode(MAP, { x = 0.25, y = FIELD_HEIGHT + 1, z = -16.75 })
      local c = start()
      run(c, 6)
      run(c, 240, { 1, 0, 0, 0 })
      local mine = world.vehicle_of(c.world, c.player).body
      local theirs = world.vehicle_of(host.session.world, c.player).body
      local radius = world.vehicle_of(c.world, c.player).radius
      assert.is_near(underside - radius, theirs.py, 1e-3)
      assert.is_near(underside - radius, mine.py, 1e-3)
      local gap = math.sqrt((mine.px - theirs.px) ^ 2 + (mine.py - theirs.py) ^ 2 + (mine.pz - theirs.pz) ^ 2)
      local speed = math.sqrt(theirs.vx ^ 2 + theirs.vy ^ 2 + theirs.vz ^ 2)
      assert.is_true(gap < speed * 4 / game_settings.tick_rate + 0.05,
        ('prediction is %.3f m from the server at %.1f m/s'):format(gap, speed))
      assert.is_false(terrain.solid(c.world.terrain, mine.px, mine.py, mine.pz))
      assert.is_false(terrain.solid(host.session.world.terrain, theirs.px, theirs.py, theirs.pz))
    end)

    it('fails the join loudly when the client cannot load the map', function()
      install_mode(MAP)
      local c = start()
      package.loaded['data.modes.field'] = {
        vehicles = { 'quad5' },
        map = { file = 'assets/maps/nowhere.vxl', voxel_size = 0.5, origin = MAP.origin },
      }
      run(c, 6)
      assert.are.equal('disconnected', c.status)
      assert.is_truthy(c.reason:find('assets/maps/nowhere.vxl', 1, true))
    end)
  end)
end)

-- A map picked by name (data/maps.lua) replaces the one the mode's data names,
-- for the session, offline play and a joining client alike.
describe('a picked map', function()
  -- The registry the specs pick from: the demo map placed as above, the same
  -- map with one-metre voxels, and an entry whose file is missing.
  local WIDE = { file = MAP.file, voxel_size = 1, origin = { x = -256, y = 64, z = -256 } }
  local WIDE_FIELD_HEIGHT = 8
  local REGISTRY = {
    demo = MAP,
    wide = WIDE,
    lost = { file = 'assets/maps/nowhere.vxl', voxel_size = 1, origin = { x = 0, y = 64, z = 0 } },
  }

  before_each(function() package.loaded['data.maps'] = REGISTRY end)
  after_each(function()
    package.loaded['data.maps'] = nil
    uninstall_mode()
  end)

  local function new_session(map)
    return session.new({ mode = 'field', settings = settings.with(), map = map })
  end

  describe('in a session', function()
    it('gives a mode without a map the picked terrain', function()
      install_mode(nil)
      local s = new_session('demo')
      assert.are.equal('demo', s.map)
      assert.are.equal(MAP.file, s.world.terrain.file)
      assert.are.equal(s.world.terrain, s.ctx.scratch.terrain_at_load)
      assert.are.equal(FIELD_HEIGHT, s.ctx.ground_height(SPAWN_X, SPAWN_Z))
    end)

    it("replaces the mode's own map", function()
      install_mode(MAP)
      local s = new_session('wide')
      assert.are.equal(1, s.world.terrain.voxel_size)
      assert.are.equal(WIDE_FIELD_HEIGHT, s.ctx.ground_height(SPAWN_X, SPAWN_Z))
    end)

    it("leaves the mode on its own map, or on none, when nothing is picked", function()
      install_mode(MAP)
      local s = new_session(nil)
      assert.is_nil(s.map)
      assert.are.equal(0.5, s.world.terrain.voxel_size)
      install_mode(nil)
      assert.is_nil(new_session(nil).world.terrain)
    end)

    it('lands vehicles on the picked terrain, the same way every time', function()
      local function fly()
        install_mode(nil)
        local s = new_session('wide')
        local vehicle = world.vehicle_of(s.world, session.add_player(s, 'ann'))
        for tick = 1, 360 do
          session.set_input(s, 1, tick < 60 and 0.6 or 0, 0.2, -0.1, 0.05)
          session.step(s)
        end
        return vehicle
      end
      local first, second = fly(), fly()
      assert.is_near(WIDE_FIELD_HEIGHT + first.radius, first.body.py, 1e-4)
      assert.are.same(first.body, second.body)
    end)

    it('keeps the picked terrain when the mode starts over', function()
      install_mode(nil)
      local s = session.new({ mode = 'field', settings = settings.with({ restart_delay = 0.05 }), map = 'demo' })
      local first_terrain = s.world.terrain
      s.ctx.scratch.done = true
      local restarted = false
      for _ = 1, 20 do
        restarted = restarted or session.step(s) == 'restarted'
      end
      assert.is_true(restarted)
      assert.are.equal(first_terrain, s.world.terrain)
    end)

    describe('refuses', function()
      local function refuses(map, ...)
        install_mode(nil)
        local ok, problem = pcall(new_session, map)
        assert.is_false(ok)
        for _, expected in ipairs({ ... }) do
          assert.is_truthy(tostring(problem):find(expected, 1, true),
            ("error '%s' does not mention '%s'"):format(tostring(problem), expected))
        end
      end

      it('a name data/maps.lua does not have, and says which it has', function()
        refuses('canyon', 'data.maps', "no map named 'canyon'", 'demo, lost, wide')
      end)

      it('something that is not a map name', function()
        refuses(7, 'data.maps', 'invalid map name')
        refuses('../hills', 'data.maps', 'invalid map name')
        refuses('', 'data.maps', 'invalid map name')
        refuses(MAP, 'data.maps', 'invalid map name')
      end)

      it('a picked map whose file is missing', function()
        refuses('lost', 'data.maps.lost', 'assets/maps/nowhere.vxl')
      end)

      it('a picked map that is placed badly', function()
        REGISTRY.bent = { file = MAP.file, voxel_size = 'big', origin = MAP.origin }
        finally(function() REGISTRY.bent = nil end)
        refuses('bent', 'data.maps.bent', 'map.voxel_size')
      end)
    end)
  end)

  describe('offline', function()
    local offline = require 'src.net.offline'

    it('is flown by the local game', function()
      install_mode(nil)
      local game = offline.new({ mode = 'field', name = 'ann', vehicle = 'quad5', settings = settings.with(), map = 'demo' })
      assert.are.equal('demo', game.session.map)
      assert.are.equal(MAP.file, game.world.terrain.file)
      local vehicle = world.vehicle_of(game.world, game.player)
      for _ = 1, 360 do game:tick(0, 0, 0, 0) end
      assert.is_near(FIELD_HEIGHT + vehicle.radius, vehicle.body.py, 1e-4)
    end)

    it('is not needed: without a pick the game flies the flat ground', function()
      install_mode(nil)
      local game = offline.new({ mode = 'field', name = 'ann', vehicle = 'quad5', settings = settings.with() })
      assert.is_nil(game.world.terrain)
    end)

    it('fails loudly when the pick is unknown', function()
      install_mode(nil)
      local ok, problem = pcall(offline.new,
        { mode = 'field', name = 'ann', vehicle = 'quad5', settings = settings.with(), map = 'canyon' })
      assert.is_false(ok)
      assert.matches("no map named 'canyon'", problem, 1, true)
    end)
  end)

  describe('over the network', function()
    local game_settings, host

    setup(function() log.set_level('error') end)
    teardown(function() log.set_level('info') end)

    local function start(map)
      game_settings = settings.with({ max_players = 2 })
      local server_end, client_end = loopback.pair()
      host = server.new({
        session = session.new({ mode = 'field', settings = game_settings, map = map }),
        transport = server_end,
        settings = game_settings,
      })
      return client.new({ transport = client_end, name = 'ann', vehicle = 'quad5', settings = game_settings })
    end

    local function run(c, ticks)
      for _ = 1, ticks do
        c:poll(1 / game_settings.tick_rate)
        c:tick(0, 0, 0, 0)
        host:poll()
        host:tick()
      end
      c:poll(0)
    end

    it('reaches the client, which loads the same terrain as the server', function()
      install_mode(nil)
      local c = start('wide')
      run(c, 6)
      assert.are.equal('joined', c.status)
      assert.are.equal('wide', c.map)
      local mine, theirs = c.world.terrain, host.session.world.terrain
      assert.are_not.equal(theirs, mine)
      assert.are.equal(theirs.file, mine.file)
      assert.are.equal(theirs.voxel_size, mine.voxel_size)
      assert.are.same({ theirs.origin_x, theirs.origin_y, theirs.origin_z }, { mine.origin_x, mine.origin_y, mine.origin_z })
      assert.are.equal(WIDE_FIELD_HEIGHT, c.ctx.ground_height(SPAWN_X, SPAWN_Z))
    end)

    it("wins over the mode's own map on the client too", function()
      install_mode(MAP)
      local c = start('wide')
      run(c, 6)
      assert.are.equal(1, c.world.terrain.voxel_size)
    end)

    it('is predicted: the client lands where the server does', function()
      install_mode(nil)
      local c = start('wide')
      run(c, 366)
      local mine = world.vehicle_of(c.world, c.player)
      local theirs = world.vehicle_of(host.session.world, c.player)
      assert.is_near(WIDE_FIELD_HEIGHT + theirs.radius, theirs.body.py, 1e-4)
      assert.is_near(theirs.body.py, mine.body.py, 1e-3)
    end)

    it("tells the client nothing was picked when the server flies the mode's own", function()
      install_mode(MAP)
      local c = start(nil)
      run(c, 6)
      assert.are.equal('joined', c.status)
      assert.is_nil(c.map)
      assert.are.equal(0.5, c.world.terrain.voxel_size)
    end)

    it('fails the join loudly when the client does not have the picked map', function()
      install_mode(nil)
      local c = start('wide')
      package.loaded['data.maps'] = { demo = MAP }
      run(c, 6)
      assert.are.equal('disconnected', c.status)
      assert.is_truthy(c.reason:find("no map named 'wide'", 1, true))
    end)
  end)
end)

-- The maps the game ships (data/maps.lua) against the modes it ships: a pilot
-- may fly any mode on any of them.
describe('the shipped maps', function()
  local lfs = require 'lfs'
  local maps = require 'src.sim.maps'
  local shipped = require 'data.maps'

  local function names()
    local found = {}
    for name in pairs(shipped) do
      found[#found + 1] = name
    end
    table.sort(found)
    return found
  end

  it('are the map files installed, each under its own name', function()
    local installed = {}
    for entry in lfs.dir('assets/maps') do
      local name = entry:match('^([%w_]+)%.vxl$')
      if name then
        installed[#installed + 1] = name
      end
    end
    table.sort(installed)
    assert.are.same(installed, names())
    for _, name in ipairs(names()) do
      assert.are.equal(('assets/maps/%s.vxl'):format(name), maps.config(name).file)
    end
  end)

  it('load in every shipped mode', function()
    for _, name in ipairs(names()) do
      for _, mode in ipairs({ 'race', 'delivery' }) do
        local s = session.new({ mode = mode, settings = settings.with(), map = name })
        assert.are.equal(shipped[name].file, s.world.terrain.file)
        session.add_player(s, 'ann')
        for _ = 1, 30 do session.step(s) end
      end
    end
  end)

  it("keep the shipped modes' spawns, gates, pads and drop zones on open, level ground", function()
    local clearance = 3
    for _, name in ipairs(names()) do
      local s = session.new({ mode = 'race', settings = settings.with(), map = name })
      local ground = s.world.ground_height
      for _, mode in ipairs({ 'race', 'delivery' }) do
        local layout = require('data.modes.' .. mode)
        for _, list in ipairs({ 'spawns', 'gates', 'pads', 'drops' }) do
          for index, point in ipairs(layout[list] or {}) do
            for dx = -clearance, clearance do
              for dz = -clearance, clearance do
                assert.are.equal(ground, s.ctx.ground_height(point.x + dx, point.z + dz),
                  ('%s: %s %s[%d] is not on level ground'):format(name, mode, list, index))
              end
            end
          end
        end
      end
    end
  end)
end)

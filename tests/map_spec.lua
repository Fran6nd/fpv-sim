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

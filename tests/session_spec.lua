local modes = require 'src.modes'
local session = require 'src.sim.session'
local world = require 'src.sim.world'
local settings = require 'tests.support.settings'

-- A minimal mode that records what the session tells it, registered under the
-- module names the mode loader looks for.
local function install_probe(overrides)
  local log = {}
  local probe = {
    id = 'probe',
    load = function(ctx) log[#log + 1] = 'load' ctx.state.loads = (ctx.state.loads or 0) + 1 end,
    step = function() log[#log + 1] = 'step' end,
    on_event = function(ctx, event)
      log[#log + 1] = event.type
      if event.type == 'player_joined' then
        ctx.spawn(event.vehicle, 0, 10, 0, 0, event.player)
      end
      if event.type == 'crash' then
        ctx.scratch.crashes = (ctx.scratch.crashes or 0) + 1
      end
    end,
    finished = function(ctx) return ctx.scratch.done == true, { winner = 'probe' } end,
  }
  for key, value in pairs(overrides or {}) do probe[key] = value end
  package.loaded['src.modes.probe'] = probe
  package.loaded['data.modes.probe'] = { vehicles = { 'quad5', 'avata2' } }
  return log
end

local function uninstall_probe()
  package.loaded['src.modes.probe'] = nil
  package.loaded['data.modes.probe'] = nil
end

describe('modes registry', function()
  after_each(uninstall_probe)

  it('loads the shipped modes', function()
    for _, id in ipairs({ 'race', 'delivery' }) do
      local mode = modes.load(id)
      assert.are.equal(id, mode.id)
      assert.is_table(modes.config(id))
    end
  end)

  it('rejects unsafe ids and modes that do not exist', function()
    assert.has_error(function() modes.load('../x') end)
    assert.has_error(function() modes.load('no_such_mode') end)
    assert.has_error(function() modes.config('a.b') end)
  end)

  it('rejects a mode that breaks the contract', function()
    install_probe({ finished = false })
    assert.has_error(function() modes.load('probe') end)
    install_probe({ id = 'other' })
    assert.has_error(function() modes.load('probe') end)
    install_probe({ draw = 'not a function' })
    assert.has_error(function() modes.load('probe') end)
  end)
end)

describe('session', function()
  local log

  before_each(function() log = install_probe() end)
  after_each(uninstall_probe)

  local function new_session(overrides)
    return session.new({ mode = 'probe', settings = settings.with(overrides) })
  end

  it('loads the mode and announces the start', function()
    new_session()
    assert.are.same({ 'load', 'session_started' }, log)
  end)

  it('gives the mode an authoritative context', function()
    local s = new_session()
    assert.is_true(s.ctx.authoritative)
    assert.are.equal(s.world, s.ctx.world)
    assert.are.equal(1 / s.settings.tick_rate, s.ctx.dt)
    assert.are.same({ 'quad5', 'avata2' }, s.ctx.config.vehicles)
  end)

  it('numbers players, announces them and routes their input', function()
    local s = new_session()
    local first = session.add_player(s, 'ann')
    local second = session.add_player(s, 'bob')
    assert.are.same({ 1, 2 }, { first, second })
    assert.are.same({ { id = 1, name = 'ann', vehicle = 'quad5' }, { id = 2, name = 'bob', vehicle = 'quad5' } }, s.ctx.players())

    session.set_input(s, second, 0.7, 0.1, 0.2, 0.3)
    assert.are.same({ throttle = 0.7, roll = 0.1, pitch = 0.2, yaw = 0.3 }, world.vehicle_of(s.world, second).input)
    assert.are.same({ throttle = 0, roll = 0, pitch = 0, yaw = 0 }, world.vehicle_of(s.world, first).input)
    assert.has_no.errors(function() session.set_input(s, 99, 1, 0, 0, 0) end)
  end)

  it('honours a vehicle request the mode allows and falls back otherwise', function()
    local s = new_session()
    session.add_player(s, 'ann', 'avata2')
    session.add_player(s, 'bob', 'ten_inch')
    session.add_player(s, 'cat', nil)
    assert.are.equal('avata2', world.vehicle_of(s.world, 1).kind)
    assert.are.equal('quad5', world.vehicle_of(s.world, 2).kind)
    assert.are.equal('quad5', world.vehicle_of(s.world, 3).kind)
  end)

  it('removes players and refuses unknown ones', function()
    local s = new_session()
    local id = session.add_player(s, 'ann')
    session.remove_player(s, id)
    assert.are.equal('player_left', log[#log])
    assert.are.equal(0, #s.players)
    assert.has_error(function() session.remove_player(s, id) end)
  end)

  it('enforces the player limit', function()
    local s = new_session({ max_players = 1 })
    session.add_player(s, 'ann')
    assert.is_true(session.is_full(s))
    assert.has_error(function() session.add_player(s, 'bob') end)
  end)

  it('steps the world and the mode once per tick', function()
    local s = new_session()
    session.step(s)
    session.step(s)
    assert.are.equal(2, s.world.tick)
    assert.are.same({ 'load', 'session_started', 'step', 'step' }, log)
  end)

  it('delivers world events to the mode and clears them', function()
    local s = new_session()
    session.add_player(s, 'ann')
    world.vehicle_of(s.world, 1).body.vy = -40
    for _ = 1, 240 do session.step(s) end
    assert.are.equal(1, s.ctx.scratch.crashes)
    assert.are.equal(0, s.world.event_count)
  end)

  it('reports the finish once, then restarts after the delay with the same players', function()
    local s = new_session({ restart_delay = 0.1 })
    session.add_player(s, 'ann')
    assert.is_nil(session.step(s))
    s.ctx.scratch.done = true
    assert.are.equal('finished', session.step(s))
    assert.are.same({ winner = 'probe' }, s.result)
    local finish_tick = s.world.tick

    local outcome
    local waited = 0
    repeat
      outcome = session.step(s)
      waited = waited + 1
    until outcome or waited > 100
    assert.are.equal('restarted', outcome)
    assert.are.equal(12, waited)
    assert.is_false(s.finished)
    assert.is_true(s.world.tick > finish_tick)
    assert.are.equal(1, s.ctx.state.loads)
    assert.is_nil(s.ctx.scratch.done)
    assert.are.equal(1, world.vehicle_of(s.world, 1).owner)
    assert.are.equal(s.world, s.ctx.world)
  end)

  it('refuses a mode whose data lists no vehicles', function()
    package.loaded['data.modes.probe'] = { vehicles = {} }
    assert.has_error(function() new_session() end)
  end)

  it('keeps non-authoritative contexts from changing the world', function()
    local context = require 'src.sim.context'
    local ctx = context.new({
      world = world.new(settings.with().world), config = {}, authoritative = false,
      tick_rate = 120, players = function() return {} end,
    })
    assert.has_error(function() ctx.spawn('quad5', 0, 0, 0, 0, 1) end)
    assert.has_error(function() ctx.despawn(1) end)
    assert.has_error(function() ctx.place({}, 0, 0, 0, 0) end)
    assert.has_error(function() ctx.set_payload({}, 1) end)
    assert.is_nil(ctx.vehicle(1))
    assert.is_nil(ctx.entity(1))
  end)
end)

describe('grid', function()
  local grid = require 'src.sim.grid'

  it('hands out the lowest free slot', function()
    assert.are.equal(1, grid.free_slot({}, 4))
    assert.are.equal(2, grid.free_slot({ a = { slot = 1 }, b = { slot = 3 } }, 4))
  end)

  it('shares slots once all are taken', function()
    local slot = grid.free_slot({ a = { slot = 1 }, b = { slot = 2 } }, 2)
    assert.is_true(slot == 1 or slot == 2)
    assert.are.equal(1, grid.free_slot({ a = { slot = 1 }, b = { slot = 2 } }, 2))
  end)
end)

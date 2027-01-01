local session = require 'src.sim.session'
local world = require 'src.sim.world'
local settings = require 'tests.support.settings'

local TICK_RATE = 120

-- A short straight track so specs can drive vehicles through gates by hand.
local function track(overrides)
  local cfg = {
    vehicles = { 'quad5', 'avata2' },
    laps = 2,
    countdown = 1,
    finish_grace = 2,
    gate_radius = 1.5,
    spawns = {
      { x = 0, y = 0.2, z = 5, yaw = 0 },
      { x = 3, y = 0.2, z = 5, yaw = 0 },
    },
    gates = {
      { x = 0, y = 2, z = 0, yaw = 0 },
      { x = 0, y = 2, z = -20, yaw = 0 },
    },
  }
  for key, value in pairs(overrides or {}) do cfg[key] = value end
  return cfg
end

describe('race mode', function()
  local s, state

  local function start(cfg, overrides)
    package.loaded['data.modes.race'] = cfg or track()
    s = session.new({ mode = 'race', settings = settings.with(overrides) })
    state = s.ctx.state
  end

  local function run(ticks)
    local outcome
    for _ = 1, ticks do
      outcome = session.step(s) or outcome
      state = s.ctx.state
    end
    return outcome
  end

  -- Carries a vehicle through gate `index` along the track direction in one tick.
  local function pass_gate(player, index, offset)
    local gate = s.ctx.config.gates[index]
    local vehicle = world.vehicle_of(s.world, player)
    world.place(vehicle, gate.x + (offset or 0), gate.y, gate.z + 0.5, 0)
    vehicle.body.vz = -TICK_RATE
    vehicle.body.thrust = 1
    run(1)
    vehicle.body.vz = 0
  end

  local function fly_lap(player)
    pass_gate(player, 1)
    pass_gate(player, 2)
  end

  after_each(function()
    package.loaded['data.modes.race'] = nil
  end)

  it('waits for a pilot, then counts down holding vehicles on the grid', function()
    start()
    assert.are.equal('waiting', state.phase)
    run(10)
    assert.are.equal('waiting', state.phase)

    local id = session.add_player(s, 'ann')
    assert.are.equal('countdown', state.phase)
    assert.are.equal(10 + TICK_RATE, state.start_tick)

    session.set_input(s, id, 1, 0, 1, 0)
    run(TICK_RATE - 1)
    local b = world.vehicle_of(s.world, id).body
    assert.are.equal('countdown', state.phase)
    assert.is_true(math.abs(b.px) < 0.01 and math.abs(b.pz - 5) < 0.01 and b.py < 0.3)

    run(2)
    assert.are.equal('racing', state.phase)
  end)

  it('gives each pilot their own grid slot and requested vehicle', function()
    start()
    local first = session.add_player(s, 'ann', 'avata2')
    local second = session.add_player(s, 'bob')
    assert.are.equal(1, state.pilots[first].slot)
    assert.are.equal(2, state.pilots[second].slot)
    assert.are.equal('avata2', world.vehicle_of(s.world, first).kind)
    assert.are.equal(3, world.vehicle_of(s.world, second).body.px)
  end)

  it('counts gates only in order, in the right direction, through the opening', function()
    start()
    local id = session.add_player(s, 'ann')
    run(TICK_RATE + 1)
    local pilot = state.pilots[id]

    pass_gate(id, 2)
    assert.are.equal(1, pilot.gate)

    pass_gate(id, 1, 5)
    assert.are.equal(1, pilot.gate)

    local vehicle = world.vehicle_of(s.world, id)
    world.place(vehicle, 0, 2, -0.5, 0)
    vehicle.body.vz = TICK_RATE
    run(1)
    assert.are.equal(1, pilot.gate)

    pass_gate(id, 1)
    assert.are.equal(2, pilot.gate)
    assert.are.equal(0, pilot.lap)
  end)

  it('times laps, keeps the best, and finishes after the last lap', function()
    start()
    local id = session.add_player(s, 'ann')
    run(TICK_RATE + 1)
    local pilot = state.pilots[id]

    run(30)
    fly_lap(id)
    assert.are.equal(1, pilot.lap)
    assert.are.equal(1, pilot.gate)
    local first_lap = pilot.last_lap
    assert.are.equal(s.world.tick - state.start_tick, first_lap)
    assert.are.equal(first_lap, pilot.best_lap)
    assert.are.equal(0, pilot.finish)

    fly_lap(id)
    assert.are.equal(2, pilot.lap)
    assert.are.equal(2, pilot.last_lap)
    assert.are.equal(2, pilot.best_lap)
    assert.are.equal(s.world.tick, pilot.finish)
    assert.are.equal('finished', state.phase)
  end)

  it('reports standings: finishers by time, then the rest by progress', function()
    start(track({ spawns = {
      { x = 0, y = 0.2, z = 5, yaw = 0 }, { x = 3, y = 0.2, z = 5, yaw = 0 }, { x = 6, y = 0.2, z = 5, yaw = 0 },
    } }))
    local ann = session.add_player(s, 'ann')
    local bob = session.add_player(s, 'bob')
    local cat = session.add_player(s, 'cat')
    run(TICK_RATE + 1)

    pass_gate(cat, 1)
    fly_lap(bob)
    fly_lap(bob)
    assert.are.equal('racing', state.phase)

    local outcome = run(2 * TICK_RATE + 1)
    assert.are.equal('finished', outcome)
    local rows = s.result.standings
    assert.are.same({ bob, cat, ann }, { rows[1].player, rows[2].player, rows[3].player })
    assert.are.equal('bob', rows[1].name)
    assert.is_number(rows[1].time)
    assert.is_nil(rows[2].time)
  end)

  it('puts a crashed pilot back at the last gate they cleared', function()
    start()
    local id = session.add_player(s, 'ann')
    run(TICK_RATE + 1)
    local vehicle = world.vehicle_of(s.world, id)

    world.place(vehicle, 30, 0.3, 30, 0)
    vehicle.body.vy = -40
    run(1)
    assert.are.same({ 0, 5 }, { vehicle.body.px, vehicle.body.pz })

    pass_gate(id, 1)
    world.place(vehicle, 30, 0.3, 30, 0)
    vehicle.body.vy = -40
    run(1)
    assert.are.same({ 0, 2, 0 }, { vehicle.body.px, vehicle.body.py, vehicle.body.pz })
    assert.are.equal(0, vehicle.body.vy)
  end)

  it('removes a leaving pilot and returns to waiting when empty', function()
    start()
    local id = session.add_player(s, 'ann')
    run(TICK_RATE + 1)
    session.remove_player(s, id)
    assert.is_nil(state.pilots[id])
    assert.are.equal(0, #s.world.entities)
    assert.are.equal('waiting', state.phase)
    session.add_player(s, 'bob')
    assert.are.equal('countdown', state.phase)
  end)

  it('restarts with everyone back on the grid', function()
    start(nil, { restart_delay = 0.5 })
    local id = session.add_player(s, 'ann')
    run(TICK_RATE + 1)
    fly_lap(id)
    fly_lap(id)
    assert.are.equal('restarted', run(TICK_RATE))
    assert.are.equal('countdown', state.phase)
    assert.are.equal(0, state.pilots[id].lap)
    assert.is_true(state.start_tick > s.world.tick)
  end)

  it('keeps state the wire can carry', function()
    local bytes = require 'src.util.bytes'
    start()
    session.add_player(s, 'ann')
    run(TICK_RATE + 5)
    assert.are.same(state, bytes.decode_value(bytes.encode_value(state)))
  end)

  it('rejects unusable tracks', function()
    assert.has_error(function() start(track({ gates = { { x = 0, y = 2, z = 0, yaw = 0 } } })) end)
    assert.has_error(function() start(track({ spawns = {} })) end)
    assert.has_error(function() start(track({ laps = 0 })) end)
    assert.has_error(function() start(track({ gates = { { x = 0, y = 2, z = 0 }, { x = 0, y = 2, z = -9, yaw = 0 } } })) end)
  end)

  it('ships a valid track', function()
    package.loaded['data.modes.race'] = nil
    assert.has_no.errors(function()
      session.new({ mode = 'race', settings = settings.with() })
    end)
  end)
end)

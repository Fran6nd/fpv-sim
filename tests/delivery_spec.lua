local session = require 'src.sim.session'
local world = require 'src.sim.world'
local settings = require 'tests.support.settings'

local TICK_RATE = 120

local function layout(overrides)
  local cfg = {
    vehicles = { 'quad5' },
    parcel = 'parcel',
    parcel_mass = 0.25,
    carry_offset = 0.2,
    pickup_radius = 1,
    handling_speed = 2.5,
    drop_radius = 1.5,
    drop_height = 1.2,
    target = 2,
    time_limit = 5,
    spawns = { { x = 0, y = 0.2, z = 5, yaw = 0 }, { x = 3, y = 0.2, z = 5, yaw = 0 } },
    pads = { { x = 0, z = -10 }, { x = 20, z = -10 } },
    drops = { { x = -10, z = -30 }, { x = 10, z = -30 }, { x = 30, z = -30 } },
  }
  for key, value in pairs(overrides or {}) do cfg[key] = value end
  return cfg
end

describe('delivery mode', function()
  local s, state

  local function start(cfg, overrides)
    package.loaded['data.modes.delivery'] = cfg or layout()
    s = session.new({ mode = 'delivery', settings = settings.with(overrides) })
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

  -- Parks a player's vehicle, motionless, at a point for one tick.
  local function hover_at(player, x, y, z)
    world.place(world.vehicle_of(s.world, player), x, y, z, 0)
    run(1)
  end

  local function pick_up(player)
    local parcel = world.get(s.world, state.order.parcel).body
    hover_at(player, parcel.px, parcel.py + 0.5, parcel.pz)
  end

  local function drop_off(player)
    local drop = s.ctx.config.drops[state.order.drop]
    hover_at(player, drop.x, 0.8, drop.z)
  end

  after_each(function()
    package.loaded['data.modes.delivery'] = nil
  end)

  it('opens the first order on the first pad and waits for a pilot', function()
    start()
    assert.are.equal('waiting', state.phase)
    local parcel = world.get(s.world, state.order.parcel)
    assert.are.equal('parcel', parcel.kind)
    assert.are.same({ 0, -10 }, { parcel.body.px, parcel.body.pz })
    assert.are.same({ 1, 1, 1, 0 }, { state.order.number, state.order.pad, state.order.drop, state.order.carrier })

    session.add_player(s, 'ann')
    assert.are.equal('flying', state.phase)
  end)

  it('lets a slow, close vehicle pick the parcel up, and loads it', function()
    start()
    local id = session.add_player(s, 'ann')
    local vehicle = world.vehicle_of(s.world, id)

    hover_at(id, 0, 5, -10)
    assert.are.equal(0, state.order.carrier)

    world.place(vehicle, 0, 0.5, -10, 0)
    vehicle.body.vx = 6
    run(1)
    assert.are.equal(0, state.order.carrier)

    pick_up(id)
    assert.are.equal(id, state.order.carrier)
    assert.are.equal(0.25, vehicle.payload)
  end)

  it('hangs the parcel under its carrier', function()
    start()
    local id = session.add_player(s, 'ann')
    pick_up(id)
    hover_at(id, 4, 6, -15)
    run(1)
    local carrier = world.vehicle_of(s.world, id).body
    local parcel = world.get(s.world, state.order.parcel).body
    assert.is_true(math.abs(parcel.px - carrier.px) < 0.05)
    assert.is_true(math.abs(parcel.pz - carrier.pz) < 0.05)
    assert.is_true(parcel.py < carrier.py)
  end)

  it('scores a delivery only low, slow and inside the zone, then opens the next order', function()
    start()
    local id = session.add_player(s, 'ann')
    local vehicle = world.vehicle_of(s.world, id)
    pick_up(id)
    local first_parcel = state.order.parcel

    hover_at(id, -10, 6, -30)
    assert.are.equal(0, state.pilots[id].score)
    hover_at(id, -10 + 4, 0.8, -30)
    assert.are.equal(0, state.pilots[id].score)
    world.place(vehicle, -10, 0.8, -30, 0)
    vehicle.body.vz = -6
    run(1)
    assert.are.equal(0, state.pilots[id].score)

    drop_off(id)
    assert.are.equal(1, state.pilots[id].score)
    assert.are.equal(0, vehicle.payload)
    assert.is_nil(world.get(s.world, first_parcel))
    assert.are.same({ 2, 2, 2, 0 }, { state.order.number, state.order.pad, state.order.drop, state.order.carrier })
    local next_parcel = world.get(s.world, state.order.parcel).body
    assert.are.same({ 20, -10 }, { next_parcel.px, next_parcel.pz })
  end)

  it('ends the round when a pilot reaches the target', function()
    start()
    local ann = session.add_player(s, 'ann')
    local bob = session.add_player(s, 'bob')
    pick_up(bob)
    drop_off(bob)
    pick_up(bob)
    local outcome
    local drop = s.ctx.config.drops[state.order.drop]
    world.place(world.vehicle_of(s.world, bob), drop.x, 0.8, drop.z, 0)
    outcome = run(1)
    assert.are.equal('finished', outcome)
    assert.are.equal('finished', state.phase)
    assert.is_nil(state.order)
    local rows = s.result.standings
    assert.are.same({ bob, 2, 'bob' }, { rows[1].player, rows[1].score, rows[1].name })
    assert.are.same({ ann, 0 }, { rows[2].player, rows[2].score })
  end)

  it('ends the round when time runs out', function()
    start()
    session.add_player(s, 'ann')
    assert.is_nil(run(5 * TICK_RATE - 1))
    assert.are.equal('finished', run(1))
    assert.are.equal(s.world.tick, state.end_tick)
  end)

  it('drops the parcel where a carrier crashes and sends them back to the grid', function()
    start()
    local id = session.add_player(s, 'ann')
    local vehicle = world.vehicle_of(s.world, id)
    pick_up(id)
    world.place(vehicle, 15, 0.3, -20, 0)
    vehicle.body.vy = -40
    run(1)
    local parcel = world.get(s.world, state.order.parcel)
    assert.are.equal(0, state.order.carrier)
    assert.are.equal(0, vehicle.payload)
    assert.is_true(math.abs(parcel.body.px - 15) < 0.5 and math.abs(parcel.body.pz + 20) < 0.5)
    assert.are.equal(s.world.ground_height + parcel.radius, parcel.body.py)
    assert.are.same({ 0, 5 }, { vehicle.body.px, vehicle.body.pz })
  end)

  it('frees the parcel when its carrier leaves', function()
    start()
    local ann = session.add_player(s, 'ann')
    local bob = session.add_player(s, 'bob')
    pick_up(ann)
    hover_at(ann, 8, 4, -18)
    session.remove_player(s, ann)
    assert.are.equal(0, state.order.carrier)
    assert.is_nil(state.pilots[ann])
    assert.is_nil(world.vehicle_of(s.world, ann))
    pick_up(bob)
    assert.are.equal(bob, state.order.carrier)
  end)

  it('gives the parcel to the lowest-numbered pilot when two reach it together', function()
    start()
    local ann = session.add_player(s, 'ann')
    local bob = session.add_player(s, 'bob')
    world.place(world.vehicle_of(s.world, bob), 0.2, 0.6, -10, 0)
    world.place(world.vehicle_of(s.world, ann), -0.2, 0.6, -10, 0)
    run(1)
    assert.are.equal(ann, state.order.carrier)
  end)

  it('keeps state the wire can carry', function()
    local bytes = require 'src.util.bytes'
    start()
    local id = session.add_player(s, 'ann')
    pick_up(id)
    assert.are.same(state, bytes.decode_value(bytes.encode_value(state)))
  end)

  it('rejects unusable layouts', function()
    assert.has_error(function() start(layout({ pads = {} })) end)
    assert.has_error(function() start(layout({ drops = { { x = 1 } } })) end)
    assert.has_error(function() start(layout({ target = 0 })) end)
    assert.has_error(function() start(layout({ parcel_mass = 'heavy' })) end)
  end)

  it('ships a valid layout', function()
    package.loaded['data.modes.delivery'] = nil
    assert.has_no.errors(function()
      session.new({ mode = 'delivery', settings = settings.with() })
    end)
  end)
end)

local session = require 'src.sim.session'
local world = require 'src.sim.world'
local settings = require 'tests.support.settings'

local TICK_RATE = 120

-- A compact layout so specs can place drones and targets by hand. Targets A and
-- B sit within one blast of each other; C is far enough to be spared.
local function layout(overrides)
  local cfg = {
    vehicles = { 'quad5' },
    target_kind = 'target',
    payload = 'PG-7',
    payload_mass = 0.5,
    blast_radius = 5,
    contact_radius = 1.2,
    drones = 3,
    base_points = 100,
    time_limit = 5,
    spawns = {
      { x = 0, y = 0.3, z = 8, yaw = 0 },
      { x = 3, y = 0.3, z = 8, yaw = 0 },
    },
    targets = {
      { x = 0, z = -10 },   -- A
      { x = 3, z = -10 },   -- B, 3 m from A (inside the blast)
      { x = 0, z = -40 },   -- C, far away (spared)
    },
  }
  for key, value in pairs(overrides or {}) do cfg[key] = value end
  return cfg
end

-- The score the mode awards for one destroyed target, recomputed here from the
-- recorded blast point so the spec checks the mode's arithmetic independently.
local function score_for(blast, x, y, z, cfg)
  local dx, dy, dz = x - blast.x, y - blast.y, z - blast.z
  local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
  local proximity = math.max(0, 1 - distance / cfg.blast_radius)
  return cfg.base_points + math.floor(cfg.base_points * proximity)
end

describe('kamikaze mode', function()
  local s, state

  local function start(cfg, overrides)
    package.loaded['data.modes.kamikaze'] = cfg or layout()
    s = session.new({ mode = 'kamikaze', settings = settings.with(overrides) })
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

  local function targets_in_world()
    local found = {}
    for _, entity in ipairs(s.world.entities) do
      if entity.kind == 'target' then
        found[#found + 1] = entity
      end
    end
    return found
  end

  -- Reads a target's position by its index in the layout, before it is destroyed.
  local function target_at(index)
    local spot = s.ctx.config.targets[index]
    for _, entity in ipairs(s.world.entities) do
      if entity.kind == 'target'
          and math.abs(entity.body.px - spot.x) < 1e-6
          and math.abs(entity.body.pz - spot.z) < 1e-6 then
        return entity
      end
    end
    return nil
  end

  -- Flies a drone into the ground at a point, hard enough to crash (and so
  -- detonate), in one tick.
  local function crash_at(player, x, z)
    local drone = world.vehicle_of(s.world, player)
    world.place(drone, x, 0.3, z, 0)
    drone.body.vy = -50
    run(1)
  end

  after_each(function()
    package.loaded['data.modes.kamikaze'] = nil
  end)

  it('places the targets on the ground and waits for a pilot', function()
    start()
    assert.are.equal('waiting', state.phase)
    assert.are.equal(3, state.targets_total)
    assert.are.equal(3, state.targets_left)

    local targets = targets_in_world()
    assert.are.equal(3, #targets)
    for _, target in ipairs(targets) do
      assert.are.equal(s.world.ground_height + target.radius, target.body.py)
    end

    local id = session.add_player(s, 'ann')
    assert.are.equal('flying', state.phase)
    assert.are.equal(3, state.pilots[id].drones_left)
    assert.is_not_nil(world.vehicle_of(s.world, id))
  end)

  it('detonates when the drone reaches a target, clearing the blast and sparing the rest', function()
    start()
    local id = session.add_player(s, 'ann')
    local a, b, c = target_at(1), target_at(2), target_at(3)
    assert.is_not_nil(a)

    local drone = world.vehicle_of(s.world, id)
    world.place(drone, a.body.px, a.body.py + 0.3, a.body.pz, 0)
    run(1)

    assert.are.equal(1, state.targets_left)
    assert.is_nil(world.get(s.world, a.id))
    assert.is_nil(world.get(s.world, b.id))
    assert.is_not_nil(world.get(s.world, c.id))
    assert.is_not_nil(state.blast)
    assert.is_true(math.abs(state.blast.x - a.body.px) < 0.01 and math.abs(state.blast.z - a.body.pz) < 0.01)
  end)

  it('scores each destroyed target by how close it was to the blast', function()
    start(layout({ targets = { { x = 0, z = -10 }, { x = 3, z = -10 } } }))
    local id = session.add_player(s, 'ann')
    local a, b = target_at(1), target_at(2)
    local ax, ay, az = a.body.px, a.body.py, a.body.pz
    local bx, by, bz = b.body.px, b.body.py, b.body.pz

    crash_at(id, ax, az)
    assert.are.equal(0, state.targets_left)

    local expected = score_for(state.blast, ax, ay, az, s.ctx.config)
      + score_for(state.blast, bx, by, bz, s.ctx.config)
    assert.are.equal(expected, state.pilots[id].score)
    -- The nearer target is worth more than the farther one.
    assert.is_true(score_for(state.blast, ax, ay, az, s.ctx.config)
      > score_for(state.blast, bx, by, bz, s.ctx.config))
  end)

  it('detonates on a hard ground impact, spending the drone', function()
    start()
    local id = session.add_player(s, 'ann')
    assert.are.equal(3, state.pilots[id].drones_left)

    crash_at(id, 50, 50)
    assert.are.equal(3, state.targets_left)          -- nothing in range was hit
    assert.are.equal(2, state.pilots[id].drones_left)
    assert.is_not_nil(state.blast)
    -- A fresh drone is launched back on the pad.
    local drone = world.vehicle_of(s.world, id)
    assert.is_not_nil(drone)
    assert.is_true(math.abs(drone.body.px) < 0.01 and math.abs(drone.body.pz - 8) < 0.01)
  end)

  it('launches a new drone after each detonation until they run out, then loses the round', function()
    start(layout({ drones = 2 }))
    local id = session.add_player(s, 'ann')

    crash_at(id, 50, 50)
    assert.are.equal(1, state.pilots[id].drones_left)
    assert.is_not_nil(world.vehicle_of(s.world, id))

    local outcome = (function()
      local drone = world.vehicle_of(s.world, id)
      world.place(drone, 50, 0.3, 50, 0)
      drone.body.vy = -50
      return run(1)
    end)()

    assert.are.equal('finished', outcome)
    assert.are.equal('finished', state.phase)
    assert.are.equal('failed', state.outcome)
    assert.are.equal(0, state.pilots[id].drones_left)
    assert.are.equal(3, state.targets_left)
    assert.is_nil(world.vehicle_of(s.world, id))
    assert.are.equal('failed', s.result.outcome)
  end)

  it('wins the round when every target is destroyed, reporting the result', function()
    start(layout({ targets = { { x = 0, z = -10 }, { x = 3, z = -10 } } }))
    local ann = session.add_player(s, 'ann')
    local a = target_at(1)

    local outcome = (function()
      local drone = world.vehicle_of(s.world, ann)
      world.place(drone, a.body.px, a.body.py + 0.3, a.body.pz, 0)
      return run(1)
    end)()

    assert.are.equal('finished', outcome)
    assert.are.equal('cleared', state.outcome)
    assert.are.equal(0, state.targets_left)
    assert.is_nil(world.vehicle_of(s.world, ann))
    assert.are.equal('cleared', s.result.outcome)
    assert.are.equal(2, s.result.destroyed)
    assert.are.equal(2, s.result.targets)
    assert.is_number(s.result.time)
    assert.are.equal(ann, s.result.standings[1].player)
    assert.are.equal('ann', s.result.standings[1].name)
    assert.are.equal(2, s.result.standings[1].destroyed)
  end)

  it('ranks pilots by score, then targets destroyed, then id', function()
    start()
    local ann = session.add_player(s, 'ann')
    local bob = session.add_player(s, 'bob')
    local a = target_at(1)
    local drone = world.vehicle_of(s.world, bob)
    world.place(drone, a.body.px, a.body.py + 0.3, a.body.pz, 0)
    run(1)

    local rows = (function()
      -- Force the finish so standings are produced, then read the result.
      state.phase = 'finished'
      state.outcome = 'failed'
      state.end_tick = s.world.tick
      local _, result = s.mode.finished(s.ctx)
      return result.standings
    end)()
    assert.are.equal(bob, rows[1].player)   -- bob scored, ann did not
    assert.are.equal(ann, rows[2].player)
  end)

  it('ends the round when time runs out', function()
    start(layout({ time_limit = 2 }))
    session.add_player(s, 'ann')
    assert.is_nil(run(2 * TICK_RATE - 1))
    assert.are.equal('finished', run(1))
    assert.are.equal('failed', state.outcome)
    assert.are.equal(s.world.tick, state.end_tick)
  end)

  it('keeps state the wire can carry', function()
    local bytes = require 'src.util.bytes'
    start()
    local id = session.add_player(s, 'ann')
    local a = target_at(1)
    local drone = world.vehicle_of(s.world, id)
    world.place(drone, a.body.px, a.body.py + 0.3, a.body.pz, 0)
    run(1)
    assert.is_not_nil(state.blast)                 -- a detonation is recorded
    assert.are.equal('flying', state.phase)        -- still targets left
    assert.are.same(state, bytes.decode_value(bytes.encode_value(state)))
  end)

  it('rejects unusable layouts', function()
    assert.has_error(function() start(layout({ targets = {} })) end)
    assert.has_error(function() start(layout({ spawns = {} })) end)
    assert.has_error(function() start(layout({ drones = 0 })) end)
    assert.has_error(function() start(layout({ blast_radius = 0 })) end)
    assert.has_error(function() start(layout({ contact_radius = 0 })) end)
    assert.has_error(function() start(layout({ payload_mass = 'heavy' })) end)
    assert.has_error(function() start(layout({ targets = { { z = -10 } } })) end)
  end)

  it('ships a valid layout', function()
    package.loaded['data.modes.kamikaze'] = nil
    assert.has_no.errors(function()
      session.new({ mode = 'kamikaze', settings = settings.with() })
    end)
  end)
end)

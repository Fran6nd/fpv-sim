local world = require 'src.sim.world'
local settings = require 'tests.support.settings'

local DT = 1 / 120

local function new_world()
  return world.new(settings.with().world)
end

local function ids(w)
  local list = {}
  for index, entity in ipairs(w.entities) do list[index] = entity.id end
  return list
end

describe('world', function()
  it('rejects incomplete settings', function()
    assert.has_error(function() world.new({ gravity = 9.81 }) end)
  end)

  describe('kinds', function()
    it('loads vehicle and static kinds from data', function()
      local w = new_world()
      assert.is_table(world.kind(w, 'quad5').model)
      assert.is_nil(world.kind(w, 'parcel').model)
      assert.are.equal(world.kind(w, 'quad5'), world.kind(w, 'quad5'))
    end)

    it('refuses names that are not plain identifiers or do not exist', function()
      local w = new_world()
      assert.has_error(function() world.kind(w, '../secrets') end)
      assert.has_error(function() world.kind(w, 'a.b') end)
      assert.has_error(function() world.kind(w, 42) end)
      assert.has_error(function() world.kind(w, 'no_such_kind') end)
    end)
  end)

  describe('entities', function()
    it('spawns with increasing ids at the given pose', function()
      local w = new_world()
      local a = world.spawn(w, 'quad5', 1, 2, 3, 0, 7)
      local b = world.spawn(w, 'parcel', 0, 0, 0, 0, 0)
      assert.are.same({ 1, 2 }, { a.id, b.id })
      assert.are.same({ 1, 2, 3 }, { a.body.px, a.body.py, a.body.pz })
      assert.are.equal(7, a.owner)
      assert.are.equal(a, world.get(w, 1))
    end)

    it('keeps entities sorted by id when inserted out of order', function()
      local w = new_world()
      world.insert(w, 5, 'parcel', 0)
      world.insert(w, 2, 'parcel', 0)
      world.insert(w, 9, 'parcel', 0)
      world.insert(w, 3, 'parcel', 0)
      assert.are.same({ 2, 3, 5, 9 }, ids(w))
      assert.are.equal(10, world.spawn(w, 'parcel', 0, 0, 0, 0, 0).id)
    end)

    it('refuses duplicate ids and unknown despawns', function()
      local w = new_world()
      world.insert(w, 1, 'parcel', 0)
      assert.has_error(function() world.insert(w, 1, 'parcel', 0) end)
      assert.has_error(function() world.despawn(w, 99) end)
    end)

    it('despawns without disturbing the order of the rest', function()
      local w = new_world()
      for _ = 1, 4 do world.spawn(w, 'parcel', 0, 0, 0, 0, 0) end
      world.despawn(w, 2)
      assert.are.same({ 1, 3, 4 }, ids(w))
      assert.is_nil(world.get(w, 2))
    end)

    it('finds the vehicle a player flies, ignoring their static entities', function()
      local w = new_world()
      world.spawn(w, 'parcel', 0, 0, 0, 0, 3)
      local vehicle = world.spawn(w, 'quad5', 0, 1, 0, 0, 3)
      world.spawn(w, 'quad5', 0, 1, 0, 0, 4)
      assert.are.equal(vehicle, world.vehicle_of(w, 3))
      assert.is_nil(world.vehicle_of(w, 8))
    end)

    it('place teleports and clears all motion', function()
      local w = new_world()
      local e = world.spawn(w, 'quad5', 0, 5, 0, 0, 1)
      world.set_input(e, 1, 0.5, 0.5, 0.5)
      for _ = 1, 60 do world.step(w, DT) end
      world.place(e, 10, 3, -4, math.pi)
      local b = e.body
      assert.are.same({ 10, 3, -4 }, { b.px, b.py, b.pz })
      assert.are.same({ 0, 0, 0, 0, 0, 0, 0 }, { b.vx, b.vy, b.vz, b.wx, b.wy, b.wz, b.thrust })
      assert.are.same({ 10, 3, -4 }, { e.last_x, e.last_y, e.last_z })
    end)
  end)

  describe('stepping', function()
    it('advances the tick and moves only entities with dynamics', function()
      local w = new_world()
      local quad = world.spawn(w, 'quad5', 0, 10, 0, 0, 1)
      local parcel = world.spawn(w, 'parcel', 0, 10, 0, 0, 0)
      for _ = 1, 30 do world.step(w, DT) end
      assert.are.equal(30, w.tick)
      assert.is_true(quad.body.py < 10)
      assert.are.equal(10, parcel.body.py)
    end)

    it('rests a vehicle on the ground and bleeds off its sliding speed', function()
      local w = new_world()
      local e = world.spawn(w, 'quad5', 0, 0.5, 0, 0, 1)
      e.body.vx = 3
      for _ = 1, 360 do world.step(w, DT) end
      assert.are.equal(w.ground_height + e.radius, e.body.py)
      assert.are.equal(0, e.body.vy)
      assert.is_true(math.abs(e.body.vx) < 0.01)
    end)

    it('reports a crash for a hard impact but not a gentle touchdown', function()
      local w = new_world()
      local e = world.spawn(w, 'quad5', 0, 0.5, 0, 0, 1)
      e.body.vy = -1
      for _ = 1, 60 do world.step(w, DT) end
      assert.are.equal(0, w.event_count)

      world.place(e, 0, 30, 0, 0)
      local crashes = 0
      for _ = 1, 600 do
        world.step(w, DT)
        for index = 1, w.event_count do
          local event = w.events[index]
          assert.are.equal('crash', event.type)
          assert.are.equal(e.id, event.entity)
          assert.is_true(event.speed > e.crash_speed)
          crashes = crashes + 1
        end
        world.clear_events(w)
      end
      assert.are.equal(1, crashes)
    end)

    it('step_entity moves one entity without ticking or emitting events', function()
      local w = new_world()
      local e = world.spawn(w, 'quad5', 0, 0.3, 0, 0, 1)
      e.body.vy = -50
      local impact = world.step_entity(w, e, DT)
      assert.is_true(impact > e.crash_speed)
      assert.are.equal(0, w.tick)
      assert.are.equal(0, w.event_count)
      assert.are.equal(0, world.step_entity(w, world.spawn(w, 'parcel', 0, 0, 0, 0, 0), DT))
    end)

    it('runs identically twice from the same inputs', function()
      local function run()
        local w = new_world()
        local a = world.spawn(w, 'quad5', 0, 1, 0, 0, 1)
        local b = world.spawn(w, 'avata2', 3, 1, 0, 0, 2)
        for step = 1, 600 do
          world.set_input(a, 0.6, math.sin(step * 0.02), 0.2, 0)
          world.set_input(b, 0.7, 0, math.cos(step * 0.03), 0.1)
          world.step(w, DT)
          world.clear_events(w)
        end
        return a.body, b.body
      end
      local a1, b1 = run()
      local a2, b2 = run()
      assert.are.same(a1, a2)
      assert.are.same(b1, b2)
    end)
  end)

  describe('queries', function()
    it('finds entities within a sphere in id order and trims the output table', function()
      local w = new_world()
      world.spawn(w, 'parcel', 0, 0, 0, 0, 0)
      world.spawn(w, 'parcel', 10, 0, 0, 0, 0)
      world.spawn(w, 'parcel', 1, 0, 0, 0, 0)
      local out = { 'stale', 'stale', 'stale', 'stale' }
      local count = world.query_sphere(w, 0, 0, 0, 2, out)
      assert.are.equal(2, count)
      assert.are.same({ 1, 3 }, { out[1].id, out[2].id })
      assert.are.equal(2, #out)
    end)

    describe('crossed_disc', function()
      local function moved(from_z, to_z, x)
        return { last_x = x or 0, last_y = 2, last_z = from_z, body = { px = x or 0, py = 2, pz = to_z } }
      end

      it('detects a pass through the opening in either direction', function()
        assert.are.equal(1, world.crossed_disc(moved(1, -1), 0, 2, 0, 0, 0, -1, 1.5))
        assert.are.equal(-1, world.crossed_disc(moved(-1, 1), 0, 2, 0, 0, 0, -1, 1.5))
      end)

      it('ignores movement that stays on one side', function()
        assert.are.equal(0, world.crossed_disc(moved(3, 1), 0, 2, 0, 0, 0, -1, 1.5))
      end)

      it('ignores a pass outside the opening', function()
        assert.are.equal(0, world.crossed_disc(moved(1, -1, 2), 0, 2, 0, 0, 0, -1, 1.5))
      end)

      it('catches a fast vehicle that jumps far past the gate in one step', function()
        assert.are.equal(1, world.crossed_disc(moved(0.4, -0.5), 0, 2, 0, 0, 0, -1, 1.5))
      end)
    end)
  end)
end)

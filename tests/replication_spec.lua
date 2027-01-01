local bytes = require 'src.util.bytes'
local replication = require 'src.sim.replication'
local world = require 'src.sim.world'
local settings = require 'tests.support.settings'

local DT = 1 / 120

local function new_world()
  return world.new(settings.with().world)
end

local function wire(delta)
  local data = replication.write(bytes.writer(), delta):finish()
  local reader = bytes.reader(data)
  local decoded = replication.read(reader)
  assert.is_true(reader:at_end())
  return decoded, #data
end

describe('replication', function()
  local w, quad, parcel

  before_each(function()
    w = new_world()
    quad = world.spawn(w, 'quad5', 0, 5, 0, 0, 1)
    parcel = world.spawn(w, 'parcel', 4, 0.15, 4, 0, 0)
    world.set_input(quad, 0.5, 0.1, 0.2, 0)
  end)

  describe('capture', function()
    it('copies state so later simulation does not alter the snapshot', function()
      local snapshot = replication.capture(w)
      local height = snapshot.by_id[quad.id].body.py
      world.step(w, DT)
      assert.are.equal(height, snapshot.by_id[quad.id].body.py)
      assert.are_not.equal(height, quad.body.py)
    end)

    it('reuses records of entities that did not change', function()
      local first = replication.capture(w)
      world.step(w, DT)
      local second = replication.capture(w, first)
      assert.are.equal(first.by_id[parcel.id], second.by_id[parcel.id])
      assert.are_not.equal(first.by_id[quad.id], second.by_id[quad.id])
      assert.are.equal(1, second.tick)
    end)

    it('sees ownership and payload changes', function()
      local first = replication.capture(w)
      parcel.owner = 2
      quad.payload = 0.25
      local second = replication.capture(w, first)
      assert.are.equal(2, second.by_id[parcel.id].owner)
      assert.are.equal(0.25, second.by_id[quad.id].payload)
      assert.are.equal(0, first.by_id[parcel.id].owner)
    end)
  end)

  describe('diff and apply', function()
    it('sends everything when there is no baseline', function()
      local delta = replication.diff(nil, replication.capture(w))
      assert.are.equal(0, delta.base_tick)
      assert.are.equal(2, #delta.changed)
      assert.are.equal(0, #delta.removed)
    end)

    it('sends only what changed, and lists what disappeared', function()
      local base = replication.capture(w)
      world.step(w, DT)
      local extra = world.spawn(w, 'parcel', 0, 0, 0, 0, 0)
      world.despawn(w, parcel.id)
      local delta = replication.diff(base, replication.capture(w, base))
      local changed = {}
      for index, record in ipairs(delta.changed) do changed[index] = record.id end
      assert.are.same({ quad.id, extra.id }, changed)
      assert.are.same({ parcel.id }, delta.removed)
      assert.are.equal(base.tick, delta.base_tick)
    end)

    it('is empty when nothing changed', function()
      local base = replication.capture(w)
      w.tick = w.tick + 1
      local delta = replication.diff(base, replication.capture(w, base))
      assert.are.equal(0, #delta.changed + #delta.removed)
    end)

    it('rebuilds the exact snapshot from baseline plus delta', function()
      local base = replication.capture(w)
      for _ = 1, 10 do world.step(w, DT) end
      world.despawn(w, parcel.id)
      world.spawn(w, 'parcel', 1, 1, 1, 0, 0)
      local target = replication.capture(w, base)
      local rebuilt = replication.apply(base, replication.diff(base, target))
      assert.are.same(target.records, rebuilt.records)
      assert.are.equal(target.tick, rebuilt.tick)
    end)

    it('refuses a delta made against a baseline it does not have', function()
      local base = replication.capture(w)
      world.step(w, DT)
      local newer = replication.capture(w, base)
      world.step(w, DT)
      local delta = replication.diff(newer, replication.capture(w, newer))
      assert.has_error(function() replication.apply(base, delta) end)
      assert.has_error(function() replication.apply(nil, delta) end)
    end)
  end)

  describe('wire format', function()
    it('round-trips a delta at float precision', function()
      local base = replication.capture(w)
      for _ = 1, 5 do world.step(w, DT) end
      world.despawn(w, parcel.id)
      local delta = replication.diff(base, replication.capture(w, base))
      local decoded = wire(delta)
      assert.are.equal(delta.tick, decoded.tick)
      assert.are.equal(delta.base_tick, decoded.base_tick)
      assert.are.same(delta.removed, decoded.removed)
      local sent, received = delta.changed[1], decoded.changed[1]
      assert.are.equal(sent.id, received.id)
      assert.are.equal(sent.kind, received.kind)
      assert.are.equal(sent.owner, received.owner)
      for field, value in pairs(sent.body) do
        assert.are.equal(bytes.to_f32(value), received.body[field])
      end
    end)

    it('makes a delta smaller than a full snapshot', function()
      for _ = 1, 20 do world.spawn(w, 'parcel', 0, 0, 0, 0, 0) end
      local base = replication.capture(w)
      world.step(w, DT)
      local current = replication.capture(w, base)
      local _, full_size = wire(replication.diff(nil, current))
      local _, delta_size = wire(replication.diff(base, current))
      assert.is_true(delta_size * 5 < full_size)
    end)
  end)

  describe('restore', function()
    it('makes another world match: creates, updates and removes entities', function()
      local mirror = new_world()
      world.insert(mirror, 40, 'parcel', 0)
      for _ = 1, 8 do world.step(w, DT) end
      quad.payload = 0.25
      replication.restore(mirror, replication.capture(w))

      assert.is_nil(world.get(mirror, 40))
      assert.are.equal(2, #mirror.entities)
      assert.are.same(quad.body, world.get(mirror, quad.id).body)
      assert.are.equal(0.25, world.get(mirror, quad.id).payload)
      assert.are.equal(w.tick, mirror.tick)
      assert.is_table(world.get(mirror, quad.id).model)
    end)

    it('replaces an entity whose id now belongs to another kind', function()
      local mirror = new_world()
      world.insert(mirror, quad.id, 'parcel', 0)
      replication.restore(mirror, replication.capture(w))
      assert.are.equal('quad5', world.get(mirror, quad.id).kind)
      assert.is_table(world.get(mirror, quad.id).model)
    end)

    it('lets a mirrored world continue the simulation identically', function()
      local mirror = new_world()
      replication.restore(mirror, replication.capture(w))
      world.set_input(world.get(mirror, quad.id), 0.5, 0.1, 0.2, 0)
      for _ = 1, 60 do
        world.step(w, DT)
        world.step(mirror, DT)
      end
      assert.are.same(quad.body, world.get(mirror, quad.id).body)
    end)
  end)

  describe('history', function()
    it('finds snapshots by tick and forgets the oldest beyond capacity', function()
      local history = replication.history(3)
      for tick = 1, 5 do history:put({ tick = tick }) end
      assert.is_nil(history:get(1))
      assert.is_nil(history:get(2))
      assert.are.equal(3, history:get(3).tick)
      assert.are.equal(5, history:latest().tick)
      history:clear()
      assert.is_nil(history:latest())
    end)

    it('rejects a zero capacity', function()
      assert.has_error(function() replication.history(0) end)
    end)
  end)
end)

-- Snapshot/delta model for networking.
--
-- A snapshot is an immutable picture of every entity at one tick. A delta holds
-- only the records that differ from a baseline snapshot the receiver is known to
-- have, plus the ids that disappeared. Records are never mutated after capture,
-- so snapshots share them freely.

local body = require 'src.sim.body'
local world = require 'src.sim.world'

local replication = {}

local FIELDS = body.FIELDS
local FIELD_COUNT = #FIELDS

local function record_matches(record, entity)
  return record.kind == entity.kind
    and record.owner == entity.owner
    and record.payload == entity.payload
    and body.equal(record.body, entity.body)
end

local function records_equal(a, b)
  if a == b then
    return true
  end
  return a.kind == b.kind
    and a.owner == b.owner
    and a.payload == b.payload
    and body.equal(a.body, b.body)
end

-- Captures the world. Pass the previous snapshot to reuse records of entities
-- that did not change, which keeps capture cheap and makes diff an identity test.
function replication.capture(w, previous)
  local records, by_id = {}, {}
  local entities = w.entities
  for index = 1, #entities do
    local entity = entities[index]
    local record = previous and previous.by_id[entity.id]
    if not (record and record_matches(record, entity)) then
      record = {
        id = entity.id,
        kind = entity.kind,
        owner = entity.owner,
        payload = entity.payload,
        body = body.copy({}, entity.body),
      }
    end
    records[index] = record
    by_id[entity.id] = record
  end
  return { tick = w.tick, records = records, by_id = by_id }
end

-- Delta that turns `base` into `snapshot`. With no base it carries everything
-- and has base_tick 0.
function replication.diff(base, snapshot)
  local changed, removed = {}, {}
  for index = 1, #snapshot.records do
    local record = snapshot.records[index]
    local old = base and base.by_id[record.id]
    if not (old and records_equal(old, record)) then
      changed[#changed + 1] = record
    end
  end
  if base then
    for index = 1, #base.records do
      local id = base.records[index].id
      if not snapshot.by_id[id] then
        removed[#removed + 1] = id
      end
    end
  end
  return {
    tick = snapshot.tick,
    base_tick = base and base.tick or 0,
    changed = changed,
    removed = removed,
  }
end

local function by_record_id(a, b)
  return a.id < b.id
end

-- Rebuilds the snapshot a delta describes. `base` must be the snapshot the
-- delta was made against (nil for a full delta).
function replication.apply(base, delta)
  if delta.base_tick ~= 0 and not (base and base.tick == delta.base_tick) then
    error(('replication: delta needs baseline tick %d, have %s'):format(
      delta.base_tick, base and tostring(base.tick) or 'none'), 2)
  end

  local by_id = {}
  if delta.base_tick ~= 0 then
    for id, record in pairs(base.by_id) do
      by_id[id] = record
    end
  end
  for index = 1, #delta.removed do
    by_id[delta.removed[index]] = nil
  end
  for index = 1, #delta.changed do
    local record = delta.changed[index]
    by_id[record.id] = record
  end

  local records = {}
  for _, record in pairs(by_id) do
    records[#records + 1] = record
  end
  table.sort(records, by_record_id)
  return { tick = delta.tick, records = records, by_id = by_id }
end

-- Makes the world match a snapshot: removes entities that are gone, creates new
-- ones, overwrites the state of the rest.
function replication.restore(w, snapshot)
  local entities = w.entities
  for index = #entities, 1, -1 do
    local entity = entities[index]
    local record = snapshot.by_id[entity.id]
    if not record or record.kind ~= entity.kind then
      world.despawn(w, entity.id)
    end
  end
  for index = 1, #snapshot.records do
    local record = snapshot.records[index]
    local entity = world.get(w, record.id) or world.insert(w, record.id, record.kind, record.owner)
    entity.owner = record.owner
    entity.payload = record.payload
    body.copy(entity.body, record.body)
  end
  w.tick = snapshot.tick
end

---------------------------------------------------------------------------------
-- Wire format
---------------------------------------------------------------------------------

function replication.write(writer, delta)
  writer:u32(delta.tick)
  writer:u32(delta.base_tick)
  writer:u16(#delta.changed)
  for index = 1, #delta.changed do
    local record = delta.changed[index]
    writer:u32(record.id)
    writer:str8(record.kind)
    writer:u16(record.owner)
    writer:f32(record.payload)
    local state = record.body
    for field = 1, FIELD_COUNT do
      writer:f32(state[FIELDS[field]])
    end
  end
  writer:u16(#delta.removed)
  for index = 1, #delta.removed do
    writer:u32(delta.removed[index])
  end
  return writer
end

function replication.read(reader)
  local delta = { tick = reader:u32(), base_tick = reader:u32(), changed = {}, removed = {} }
  for index = 1, reader:u16() do
    local record = {
      id = reader:u32(),
      kind = reader:str8(),
      owner = reader:u16(),
      payload = reader:f32(),
      body = {},
    }
    for field = 1, FIELD_COUNT do
      record.body[FIELDS[field]] = reader:f32()
    end
    delta.changed[index] = record
  end
  for index = 1, reader:u16() do
    delta.removed[index] = reader:u32()
  end
  return delta
end

---------------------------------------------------------------------------------
-- History
---------------------------------------------------------------------------------

local History = {}
History.__index = History

-- Keeps the most recent `capacity` snapshots so deltas can be made against, or
-- applied to, a baseline from a few ticks ago.
function replication.history(capacity)
  if type(capacity) ~= 'number' or capacity < 1 then
    error(('replication: history capacity must be >= 1, got %s'):format(tostring(capacity)), 2)
  end
  return setmetatable({ capacity = capacity, snapshots = {} }, History)
end

function History:put(snapshot)
  local snapshots = self.snapshots
  snapshots[#snapshots + 1] = snapshot
  if #snapshots > self.capacity then
    table.remove(snapshots, 1)
  end
end

function History:get(tick)
  local snapshots = self.snapshots
  for index = #snapshots, 1, -1 do
    if snapshots[index].tick == tick then
      return snapshots[index]
    end
  end
  return nil
end

function History:latest()
  return self.snapshots[#self.snapshots]
end

function History:clear()
  self.snapshots = {}
end

return replication

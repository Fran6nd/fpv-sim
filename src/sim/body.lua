-- Rigid-body state shared by every entity: position, velocity, orientation
-- (unit quaternion), body-frame angular velocity and normalized motor output.
-- One flat table of numbers per entity, mutated in place by the dynamics code.

local body = {}

-- Field order is the wire order used by replication. Append only.
body.FIELDS = {
  'px', 'py', 'pz',
  'vx', 'vy', 'vz',
  'qx', 'qy', 'qz', 'qw',
  'wx', 'wy', 'wz',
  'thrust',
}

local FIELDS = body.FIELDS
local FIELD_COUNT = #FIELDS

function body.new()
  return {
    px = 0, py = 0, pz = 0,
    vx = 0, vy = 0, vz = 0,
    qx = 0, qy = 0, qz = 0, qw = 1,
    wx = 0, wy = 0, wz = 0,
    thrust = 0,
  }
end

function body.copy(target, source)
  for i = 1, FIELD_COUNT do
    local field = FIELDS[i]
    target[field] = source[field]
  end
  return target
end

function body.equal(a, b)
  for i = 1, FIELD_COUNT do
    local field = FIELDS[i]
    if a[field] ~= b[field] then
      return false
    end
  end
  return true
end

return body

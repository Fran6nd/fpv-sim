-- Quaternion helpers on plain numbers (x, y, z, w). Everything takes and returns
-- scalars so hot paths allocate nothing.
--
-- Conventions (same as LÖVR): right-handed, +X right, +Y up, -Z forward.

local quat = {}

local sqrt, sin, cos, acos = math.sqrt, math.sin, math.cos, math.acos

function quat.normalize(x, y, z, w)
  local length = sqrt(x * x + y * y + z * z + w * w)
  if length == 0 then
    return 0, 0, 0, 1
  end
  return x / length, y / length, z / length, w / length
end

function quat.multiply(ax, ay, az, aw, bx, by, bz, bw)
  return aw * bx + ax * bw + ay * bz - az * by,
         aw * by - ax * bz + ay * bw + az * bx,
         aw * bz + ax * by - ay * bx + az * bw,
         aw * bw - ax * bx - ay * by - az * bz
end

-- Rotates vector (vx, vy, vz) by unit quaternion q.
function quat.rotate(qx, qy, qz, qw, vx, vy, vz)
  local tx = 2 * (qy * vz - qz * vy)
  local ty = 2 * (qz * vx - qx * vz)
  local tz = 2 * (qx * vy - qy * vx)
  return vx + qw * tx + (qy * tz - qz * ty),
         vy + qw * ty + (qz * tx - qx * tz),
         vz + qw * tz + (qx * ty - qy * tx)
end

function quat.from_axis_angle(angle, ax, ay, az)
  local half = angle * 0.5
  local s = sin(half)
  return ax * s, ay * s, az * s, cos(half)
end

-- Heading only: rotation of `yaw` radians about +Y (positive turns left).
function quat.from_yaw(yaw)
  return quat.from_axis_angle(yaw, 0, 1, 0)
end

-- Returns angle, ax, ay, az for APIs that take angle/axis rotations.
function quat.to_angle_axis(x, y, z, w)
  if w > 1 then w = 1 elseif w < -1 then w = -1 end
  local s = sqrt(1 - w * w)
  if s < 1e-6 then
    return 0, 0, 1, 0
  end
  return 2 * acos(w), x / s, y / s, z / s
end

-- Advances orientation q by body-frame angular velocity (wx, wy, wz) over dt.
function quat.integrate(qx, qy, qz, qw, wx, wy, wz, dt)
  local half = 0.5 * dt
  local dx = (qw * wx + qy * wz - qz * wy) * half
  local dy = (qw * wy - qx * wz + qz * wx) * half
  local dz = (qw * wz + qx * wy - qy * wx) * half
  local dw = (-qx * wx - qy * wy - qz * wz) * half
  return quat.normalize(qx + dx, qy + dy, qz + dz, qw + dw)
end

-- Normalized lerp along the shortest arc. Adequate for the small angular steps
-- between consecutive network snapshots.
function quat.nlerp(ax, ay, az, aw, bx, by, bz, bw, t)
  if ax * bx + ay * by + az * bz + aw * bw < 0 then
    bx, by, bz, bw = -bx, -by, -bz, -bw
  end
  return quat.normalize(
    ax + (bx - ax) * t,
    ay + (by - ay) * t,
    az + (bz - az) * t,
    aw + (bw - aw) * t)
end

return quat

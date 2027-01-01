-- FPV camera maths: where the camera sits on a vehicle and what it sees. Pure
-- calculation, no drawing, so every output (screen, goggles, headset) shares it.

local quat = require 'src.util.quat'

local camera = {}

-- World pose of the camera for a vehicle at the given pose.
--   mount    the kind's camera table: { forward, up } offsets in metres
--   tilt     camera uptilt in radians
-- Returns x, y, z, qx, qy, qz, qw.
function camera.pose(px, py, pz, qx, qy, qz, qw, mount, tilt)
  local ox, oy, oz = quat.rotate(qx, qy, qz, qw, 0, mount.up, -mount.forward)
  local tx, ty, tz, tw = quat.from_axis_angle(tilt, 1, 0, 0)
  local cx, cy, cz, cw = quat.multiply(qx, qy, qz, qw, tx, ty, tz, tw)
  return px + ox, py + oy, pz + oz, cx, cy, cz, cw
end

-- Half-angles of the view frustum for a horizontal field of view (radians) and
-- an image aspect ratio (width / height). Returns horizontal, vertical.
function camera.half_angles(horizontal_fov, aspect)
  local horizontal = horizontal_fov * 0.5
  return horizontal, math.atan(math.tan(horizontal) / aspect)
end

-- Largest rectangle of the given aspect ratio centred inside a surface.
-- Returns x, y, width, height in the surface's pixels.
function camera.letterbox(surface_width, surface_height, aspect)
  local width, height = surface_width, surface_width / aspect
  if height > surface_height then
    width, height = surface_height * aspect, surface_height
  end
  return (surface_width - width) * 0.5, (surface_height - height) * 0.5, width, height
end

-- Pose of pose B expressed in the frame of pose A (both as position +
-- quaternion). Used to keep each eye's offset from the head when the head pose
-- is replaced by the FPV camera.
function camera.relative(ax, ay, az, aqx, aqy, aqz, aqw, bx, by, bz, bqx, bqy, bqz, bqw)
  local rx, ry, rz = quat.rotate(-aqx, -aqy, -aqz, aqw, bx - ax, by - ay, bz - az)
  local qx, qy, qz, qw = quat.multiply(-aqx, -aqy, -aqz, aqw, bqx, bqy, bqz, bqw)
  return rx, ry, rz, qx, qy, qz, qw
end

-- Pose B (given relative to A) back in world space: the inverse of relative().
function camera.compose(ax, ay, az, aqx, aqy, aqz, aqw, rx, ry, rz, rqx, rqy, rqz, rqw)
  local ox, oy, oz = quat.rotate(aqx, aqy, aqz, aqw, rx, ry, rz)
  local qx, qy, qz, qw = quat.multiply(aqx, aqy, aqz, aqw, rqx, rqy, rqz, rqw)
  return ax + ox, ay + oy, az + oz, qx, qy, qz, qw
end

return camera

local quat = require 'src.util.quat'

local function near(expected, actual, tolerance)
  assert.is_true(math.abs(expected - actual) <= (tolerance or 1e-9),
    ('expected %s, got %s'):format(expected, actual))
end

describe('quat', function()
  it('rotates forward to the left with a positive yaw', function()
    local x, y, z = quat.rotate(0, 0, 0, 1, 0, 0, -1)
    near(0, x) near(0, y) near(-1, z)

    local qx, qy, qz, qw = quat.from_yaw(math.pi / 2)
    x, y, z = quat.rotate(qx, qy, qz, qw, 0, 0, -1)
    near(-1, x) near(0, y) near(0, z, 1e-9)
  end)

  it('composes rotations in multiplication order', function()
    local ax, ay, az, aw = quat.from_axis_angle(math.pi / 2, 0, 1, 0)
    local bx, by, bz, bw = quat.from_axis_angle(math.pi / 2, 1, 0, 0)
    local cx, cy, cz, cw = quat.multiply(ax, ay, az, aw, bx, by, bz, bw)
    local x1, y1, z1 = quat.rotate(cx, cy, cz, cw, 0, 0, -1)
    local tx, ty, tz = quat.rotate(bx, by, bz, bw, 0, 0, -1)
    local x2, y2, z2 = quat.rotate(ax, ay, az, aw, tx, ty, tz)
    near(x2, x1) near(y2, y1) near(z2, z1)
  end)

  it('normalizes, and maps a zero quaternion to identity', function()
    local x, y, z, w = quat.normalize(0, 0, 0, 2)
    assert.are.same({ 0, 0, 0, 1 }, { x, y, z, w })
    assert.are.same({ 0, 0, 0, 1 }, { quat.normalize(0, 0, 0, 0) })
  end)

  it('round-trips through angle and axis', function()
    local qx, qy, qz, qw = quat.from_axis_angle(1.2, 0, 0.6, 0.8)
    local angle, ax, ay, az = quat.to_angle_axis(qx, qy, qz, qw)
    near(1.2, angle) near(0, ax) near(0.6, ay) near(0.8, az)
  end)

  it('gives a usable axis for the identity rotation', function()
    local angle, ax, ay, az = quat.to_angle_axis(0, 0, 0, 1)
    near(0, angle)
    near(1, math.sqrt(ax * ax + ay * ay + az * az))
  end)

  it('integrates a constant body rate to the expected angle', function()
    local qx, qy, qz, qw = 0, 0, 0, 1
    local rate, dt, steps = math.pi / 2, 1 / 1000, 1000
    for _ = 1, steps do
      qx, qy, qz, qw = quat.integrate(qx, qy, qz, qw, 0, rate, 0, dt)
    end
    local angle, _, ay = quat.to_angle_axis(qx, qy, qz, qw)
    near(math.pi / 2, angle, 1e-4)
    near(1, ay, 1e-6)
    near(1, math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw), 1e-12)
  end)

  it('interpolates along the shortest arc', function()
    local ax, ay, az, aw = quat.from_yaw(0.2)
    local bx, by, bz, bw = quat.from_yaw(0.6)
    local x, y, z, w = quat.nlerp(ax, ay, az, aw, -bx, -by, -bz, -bw, 0.5)
    local angle = quat.to_angle_axis(x, y, z, w)
    near(0.4, angle, 1e-3)
  end)
end)

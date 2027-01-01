local camera = require 'src.render.camera'
local quat = require 'src.util.quat'

local function near(expected, actual, tolerance)
  assert.is_true(math.abs(expected - actual) <= (tolerance or 1e-9),
    ('expected %s, got %s'):format(expected, actual))
end

describe('camera', function()
  local mount = { forward = 0.1, up = 0.02 }

  it('sits ahead of and above a level vehicle', function()
    local x, y, z, qx, qy, qz, qw = camera.pose(5, 2, -3, 0, 0, 0, 1, mount, 0)
    near(5, x) near(2.02, y) near(-3.1, z)
    assert.are.same({ 0, 0, 0, 1 }, { qx, qy, qz, qw })
  end)

  it('follows the vehicle heading', function()
    local qx, qy, qz, qw = quat.from_yaw(math.pi / 2)
    local x, y, z = camera.pose(0, 0, 0, qx, qy, qz, qw, mount, 0)
    near(-0.1, x) near(0.02, y) near(0, z)
  end)

  it('tilts the view up by the camera tilt', function()
    local _, _, _, qx, qy, qz, qw = camera.pose(0, 0, 0, 0, 0, 0, 1, mount, math.rad(30))
    local x, y, z = quat.rotate(qx, qy, qz, qw, 0, 0, -1)
    near(0, x) near(math.sin(math.rad(30)), y) near(-math.cos(math.rad(30)), z)
  end)

  it('derives the vertical half angle from the aspect ratio', function()
    local horizontal, vertical = camera.half_angles(math.rad(90), 16 / 9)
    near(math.rad(45), horizontal)
    near(math.atan(9 / 16), vertical)
  end)

  it('letterboxes wide and tall surfaces', function()
    assert.are.same({ 0, 0, 1280, 720 }, { camera.letterbox(1280, 720, 16 / 9) })
    local x, y, w, h = camera.letterbox(1000, 1000, 2)
    assert.are.same({ 0, 250, 1000, 500 }, { x, y, w, h })
    x, y, w, h = camera.letterbox(2000, 500, 2)
    assert.are.same({ 500, 0, 1000, 500 }, { x, y, w, h })
  end)

  it('compose undoes relative', function()
    local aqx, aqy, aqz, aqw = quat.from_axis_angle(0.7, 0, 1, 0)
    local bqx, bqy, bqz, bqw = quat.from_axis_angle(-0.3, 1, 0, 0)
    local rx, ry, rz, rqx, rqy, rqz, rqw = camera.relative(1, 2, 3, aqx, aqy, aqz, aqw, 4, 6, 8, bqx, bqy, bqz, bqw)
    local x, y, z, qx, qy, qz, qw = camera.compose(1, 2, 3, aqx, aqy, aqz, aqw, rx, ry, rz, rqx, rqy, rqz, rqw)
    near(4, x) near(6, y) near(8, z)
    near(bqx, qx) near(bqy, qy) near(bqz, qz) near(bqw, qw)
  end)

  it('keeps an eye offset rigid when the head is replaced by the camera', function()
    local rx, ry, rz, rqx, rqy, rqz, rqw = camera.relative(0, 1.7, 0, 0, 0, 0, 1, 0.032, 1.7, 0, 0, 0, 0, 1)
    local cqx, cqy, cqz, cqw = quat.from_yaw(math.pi / 2)
    local x, y, z = camera.compose(10, 5, 10, cqx, cqy, cqz, cqw, rx, ry, rz, rqx, rqy, rqz, rqw)
    near(10, x) near(5, y) near(10 - 0.032, z)
  end)
end)

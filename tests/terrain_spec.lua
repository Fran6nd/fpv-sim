-- Voxel terrain: queries, the moving-sphere collision, and the world using it.

local terrain = require 'src.sim.terrain'
local world = require 'src.sim.world'
local settings = require 'tests.support.settings'
local voxels = require 'tests.support.voxels'

local DT = 1 / 120
local EPSILON = 1e-6

-- A 24 x 24 x 8 block of voxels:
--   a floor two voxels thick (map z 6 and 7),
--   a wall one voxel thick across the whole map at map x 12, up to map z 1,
--   a slab floating over the floor at map x 2..4, y 2..4, z 2.
local function shape(x, y, z)
  if z >= 6 then
    return true
  end
  if x == 12 and z >= 1 then
    return true
  end
  return z == 2 and x >= 2 and x <= 4 and y >= 2 and y <= 4
end

-- With 1 m voxels and the origin at height 8: the floor's surface is at y = 2,
-- the wall spans x 12..13 and rises to y = 7, the slab spans y 5..6.
local function new_terrain(voxel_size, origin)
  return terrain.new(voxels.grid(24, 24, 8, shape), {
    voxel_size = voxel_size or 1,
    origin = origin or { x = 0, y = 8, z = 0 },
  })
end

local function move(t, out, from, to, radius, velocity)
  velocity = velocity or { 0, 0, 0 }
  terrain.move_sphere(t, out, from[1], from[2], from[3], to[1], to[2], to[3], radius,
    velocity[1], velocity[2], velocity[3])
  return out
end

describe('terrain', function()
  describe('construction', function()
    it('refuses a placement that makes no sense', function()
      local grid = voxels.grid(2, 2, 2, function() return true end)
      assert.has_error(function() terrain.new(grid, { voxel_size = 0, origin = { x = 0, y = 0, z = 0 } }) end)
      assert.has_error(function() terrain.new(grid, { voxel_size = -1, origin = { x = 0, y = 0, z = 0 } }) end)
      assert.has_error(function() terrain.new(grid, { voxel_size = 1, origin = { 0, 0, 0 } }) end)
      assert.has_error(function() terrain.new({}, { voxel_size = 1, origin = { x = 0, y = 0, z = 0 } }) end)
    end)

    it('knows the level of its highest voxel', function()
      assert.are.equal(1, new_terrain().highest)
      assert.are.equal(3, terrain.new(voxels.grid(4, 4, 6, function(_, _, z) return z >= 3 end),
        { voxel_size = 1, origin = { x = 0, y = 0, z = 0 } }).highest)
    end)
  end)

  describe('solid', function()
    local t = new_terrain()

    it('maps world axes onto the map: x to x, z to y, up to -z', function()
      assert.is_true(terrain.solid(t, 5.5, 1.5, 5.5))
      assert.is_false(terrain.solid(t, 5.5, 2.5, 5.5))
      assert.is_true(terrain.solid(t, 12.5, 6.5, 20.5))
      assert.is_false(terrain.solid(t, 12.5, 7.5, 20.5))
      assert.is_false(terrain.solid(t, 11.5, 6.5, 20.5))
      -- The slab is at map y 2..4, which is world z.
      assert.is_true(terrain.solid(t, 3.5, 5.5, 2.5))
      assert.is_false(terrain.solid(t, 3.5, 5.5, 5.5))
    end)

    it('is air everywhere outside the map', function()
      assert.is_false(terrain.solid(t, -0.5, 1, 5))
      assert.is_false(terrain.solid(t, 24.5, 1, 5))
      assert.is_false(terrain.solid(t, 5, 1, -0.5))
      assert.is_false(terrain.solid(t, 5, -0.5, 5))
      assert.is_false(terrain.solid(t, 5, 8.5, 5))
    end)

    it('follows the voxel size and the origin', function()
      local small = new_terrain(0.25, { x = 100, y = 10, z = -50 })
      -- The floor's surface is 6 voxels below the origin: y = 10 - 6 * 0.25.
      assert.is_true(terrain.solid(small, 101, 8.4, -49))
      assert.is_false(terrain.solid(small, 101, 8.6, -49))
      assert.is_false(terrain.solid(small, 99.9, 8.4, -49))
      assert.is_true(terrain.solid(small, 103.1, 9.0, -49))
    end)
  end)

  describe('height', function()
    local t = new_terrain()

    it('gives the top of the highest voxel under a point', function()
      assert.are.equal(2, terrain.height(t, 8.5, 8.5))
      assert.are.equal(7, terrain.height(t, 12.5, 8.5))
      assert.are.equal(6, terrain.height(t, 3.5, 3.5))
    end)

    it('gives the first surface at or below a starting height', function()
      assert.are.equal(6, terrain.height(t, 3.5, 3.5, 7.5))
      assert.are.equal(2, terrain.height(t, 3.5, 3.5, 4.9))
      assert.are.equal(2, terrain.height(t, 8.5, 8.5, 100))
    end)

    it('gives nothing beside the map or under its last voxel', function()
      assert.is_nil(terrain.height(t, -1, 8))
      assert.is_nil(terrain.height(t, 8, 24.5))
      assert.is_nil(terrain.height(t, 8.5, 8.5, -0.5))
    end)
  end)

  describe('raycast', function()
    local t = new_terrain()

    it('hits the floor from above and reports the face normal', function()
      local fraction, nx, ny, nz = terrain.raycast(t, 8.5, 7, 8.5, 8.5, -3, 8.5)
      assert.is_near(0.5, fraction, EPSILON)
      assert.are.same({ 0, 1, 0 }, { nx, ny, nz })
    end)

    it('hits the wall from either side', function()
      local fraction, nx, ny, nz = terrain.raycast(t, 8, 4, 8.5, 16, 4, 8.5)
      assert.is_near(0.5, fraction, EPSILON)
      assert.are.same({ -1, 0, 0 }, { nx, ny, nz })
      fraction, nx, ny, nz = terrain.raycast(t, 17, 4, 8.5, 9, 4, 8.5)
      assert.is_near(0.5, fraction, EPSILON)
      assert.are.same({ 1, 0, 0 }, { nx, ny, nz })
    end)

    it('hits the underside of the slab from below', function()
      local fraction, nx, ny, nz = terrain.raycast(t, 3.5, 3, 3.5, 3.5, 7, 3.5)
      assert.is_near(0.5, fraction, EPSILON)
      assert.are.same({ 0, -1, 0 }, { nx, ny, nz })
    end)

    it('hits a face along world z', function()
      local fraction, nx, ny, nz = terrain.raycast(t, 3.5, 5.5, 0.5, 3.5, 5.5, 3.5)
      assert.is_near(0.5, fraction, EPSILON)
      assert.are.same({ 0, 0, -1 }, { nx, ny, nz })
    end)

    it('enters the map from outside', function()
      local fraction, nx, ny, nz = terrain.raycast(t, 8.5, 20, 8.5, 8.5, 0, 8.5)
      assert.is_near(0.9, fraction, EPSILON)
      assert.are.same({ 0, 1, 0 }, { nx, ny, nz })
      fraction, nx = terrain.raycast(t, -10, 1.5, 8.5, 10, 1.5, 8.5)
      assert.is_near(0.5, fraction, EPSILON)
      assert.are.equal(-1, nx)
    end)

    it('reports nothing for a clear segment', function()
      assert.is_nil(terrain.raycast(t, 2, 4, 8.5, 11, 4, 8.5))
      assert.is_nil(terrain.raycast(t, 8, 7.5, 8, 16, 7.5, 8))
      assert.is_nil(terrain.raycast(t, 8, 20, 8, 16, 30, 8))
      assert.is_nil(terrain.raycast(t, -5, 4, -5, -5, 0, -5))
      assert.is_nil(terrain.raycast(t, 8, 4, 8, 8, 4, 8))
    end)

    it('stops where the segment ends', function()
      assert.is_nil(terrain.raycast(t, 8.5, 7, 8.5, 8.5, 2.1, 8.5))
      assert.is_not_nil(terrain.raycast(t, 8.5, 7, 8.5, 8.5, 1.9, 8.5))
    end)

    it('reports a start inside the terrain at once', function()
      local fraction, nx, ny, nz = terrain.raycast(t, 8.5, 1.5, 8.5, 8.5, 6, 8.5)
      assert.are.same({ 0, 0, 0, 0 }, { fraction, nx, ny, nz })
    end)
  end)

  describe('moving sphere', function()
    local t = new_terrain()
    local out = {}

    it('passes through open air untouched', function()
      move(t, out, { 5, 5, 8 }, { 5.3, 4.9, 8.2 }, 0.2, { 1, 2, 3 })
      assert.is_false(out.hit)
      assert.are.same({ 5.3, 4.9, 8.2 }, { out.x, out.y, out.z })
      assert.are.same({ 1, 2, 3 }, { out.vx, out.vy, out.vz })
      assert.are.equal(0, out.speed)
    end)

    it('comes to rest on the floor', function()
      move(t, out, { 8.5, 2.5, 8.5 }, { 8.5, 2.1, 8.5 }, 0.2, { 0, -4, 0 })
      assert.is_true(out.hit)
      assert.is_near(2.2, out.y, EPSILON)
      assert.is_near(8.5, out.x, EPSILON)
      assert.is_near(8.5, out.z, EPSILON)
      assert.is_near(0, out.vy, EPSILON)
      assert.is_near(4, out.speed, EPSILON)
      assert.is_near(1, out.ny, EPSILON)
      assert.is_near(0, out.nx, EPSILON)
      assert.is_near(0, out.nz, EPSILON)
    end)

    it('stays at rest when pressed into the floor again and again', function()
      local y, vy = 2.2, 0
      for _ = 1, 200 do
        vy = vy - 9.81 * DT
        move(t, out, { 8.3, y, 8.7 }, { 8.3, y + vy * DT, 8.7 }, 0.2, { 0, vy, 0 })
        y, vy = out.y, out.vy
        assert.is_near(2.2, y, EPSILON)
      end
      assert.is_near(9.81 * DT, out.speed, EPSILON)
    end)

    it('stops at a wall and keeps the speed it had along it', function()
      move(t, out, { 11.5, 4, 8.5 }, { 11.95, 4, 8.6 }, 0.2, { 9, 0, 2 })
      assert.is_true(out.hit)
      assert.is_near(11.8, out.x, EPSILON)
      assert.is_near(0, out.vx, EPSILON)
      assert.is_near(2, out.vz, EPSILON)
      assert.is_near(9, out.speed, EPSILON)
      assert.is_near(-1, out.nx, EPSILON)
    end)

    it('slides along a wall instead of sticking to it', function()
      move(t, out, { 11.7, 4, 8 }, { 12.1, 4, 8.4 }, 0.2, { 5, 0, 5 })
      assert.is_near(11.8, out.x, EPSILON)
      assert.is_near(8.4, out.z, EPSILON)
      assert.is_near(5, out.vz, EPSILON)
    end)

    it('slides along the floor while falling onto it', function()
      move(t, out, { 8, 2.25, 8 }, { 8.3, 2.05, 8 }, 0.2, { 6, -4, 0 })
      assert.is_near(2.2, out.y, EPSILON)
      assert.is_near(8.3, out.x, EPSILON)
      assert.is_near(6, out.vx, EPSILON)
      assert.is_near(0, out.vy, EPSILON)
    end)

    it('is held by the floor and the wall at once in a corner', function()
      move(t, out, { 11.6, 2.4, 8.5 }, { 12.0, 2.0, 8.5 }, 0.2, { 3, -3, 0 })
      assert.is_near(11.8, out.x, EPSILON)
      assert.is_near(2.2, out.y, EPSILON)
      assert.is_near(0, out.vx, EPSILON)
      assert.is_near(0, out.vy, EPSILON)
      assert.is_near(3, out.speed, EPSILON)
    end)

    it('bumps its head on the underside of the slab', function()
      move(t, out, { 3.5, 4.5, 3.5 }, { 3.5, 4.95, 3.5 }, 0.2, { 0, 7, 0 })
      assert.is_near(4.8, out.y, EPSILON)
      assert.is_near(0, out.vy, EPSILON)
      assert.is_near(-1, out.ny, EPSILON)
      assert.is_near(7, out.speed, EPSILON)
    end)

    it('rolls off an outside edge along a slanted normal', function()
      -- The top edge of the wall, approached from above and beside it.
      move(t, out, { 11.8, 7.3, 8.5 }, { 11.9, 7.1, 8.5 }, 0.2, { 1, -2, 0 })
      assert.is_true(out.hit)
      assert.is_true(out.nx < 0 and out.ny > 0)
      local dx, dy = out.x - 12, out.y - 7
      assert.is_near(0.2, math.sqrt(dx * dx + dy * dy), EPSILON)
    end)

    it('is pushed out through the nearest open face when it starts inside', function()
      move(t, out, { 8.5, 1.9, 8.5 }, { 8.5, 1.9, 8.5 }, 0.2)
      assert.is_near(2.2, out.y, EPSILON)
      move(t, out, { 12.9, 4.5, 8.5 }, { 12.9, 4.5, 8.5 }, 0.2)
      assert.is_near(13.2, out.x, EPSILON)
      assert.is_near(1, out.nx, EPSILON)
    end)

    it('is lifted to the surface when it starts buried', function()
      local buried = terrain.new(voxels.grid(5, 5, 6, function(_, _, z) return z >= 1 end),
        { voxel_size = 1, origin = { x = 0, y = 6, z = 0 } })
      move(buried, out, { 2.5, 2.5, 2.5 }, { 2.5, 2.5, 2.5 }, 0.3)
      assert.is_near(5.3, out.y, EPSILON)
      assert.is_near(2.5, out.x, EPSILON)
      assert.is_near(1, out.ny, EPSILON)
    end)

    it('works with small voxels and an origin away from zero', function()
      local small = new_terrain(0.25, { x = 100, y = 10, z = -50 })
      move(small, out, { 101, 8.8, -49 }, { 101, 8.55, -49 }, 0.1, { 0, -3, 0 })
      assert.is_near(8.6, out.y, EPSILON)
      assert.is_near(3, out.speed, EPSILON)
    end)

    it('handles a sphere larger than a voxel', function()
      move(t, out, { 8.5, 4.5, 8.5 }, { 8.5, 3.0, 8.5 }, 1.6, { 0, -5, 0 })
      assert.is_near(3.6, out.y, EPSILON)
      move(t, out, { 9, 5, 8.5 }, { 11, 5, 8.5 }, 1.6, { 20, 0, 0 })
      assert.is_near(10.4, out.x, EPSILON)
    end)

    describe('against a wall one voxel thick', function()
      -- Avata-sized sphere, half-metre voxels: the wall spans x 6..6.5 and
      -- rises from the floor at y = 1 to y = 3.5.
      local radius, voxel_size = 0.12, 0.5
      local thin = new_terrain(voxel_size, { x = 0, y = 4, z = 0 })
      local limit = terrain.MAX_STEPS * terrain.STEP_FRACTION * math.min(radius, voxel_size)

      it('documents its limit: 1.92 m a tick, 230 m/s at 120 Hz, for this sphere', function()
        assert.is_near(1.92, limit, 1e-9)
      end)

      it('never lets the sphere through at any speed up to the limit', function()
        for _, speed in ipairs({ 5, 30, 60, 120, 200, limit / DT }) do
          local travel = speed * DT
          for offset = 0, 2, 0.0137 do
            local start = 6 - radius - offset
            move(thin, out, { start, 2.5, 3 }, { start + travel, 2.5, 3 }, radius, { speed, 0, 0 })
            if start + travel > 6 - radius then
              assert.is_true(out.hit, ('no contact at %g m/s from %g'):format(speed, start))
              assert.is_near(6 - radius, out.x, EPSILON)
              assert.is_near(speed, out.speed, 1e-6 * speed)
            else
              assert.is_false(out.hit)
            end
          end
        end
      end)

      it('holds from the other side and at an angle too', function()
        for offset = 0, 1.5, 0.0171 do
          local start = 6.5 + radius + offset
          move(thin, out, { start, 2.5, 3 }, { start - 1.9, 2.3, 3.4 }, radius, { -228, -24, 48 })
          assert.is_true(out.x >= 6.5 + radius - EPSILON, ('went through from %g'):format(start))
        end
      end)
    end)

    it('gives the same result for the same move, every time', function()
      local first, second = {}, {}
      local position, velocity = { 10.2, 3.1, 7.7 }, { 14, -9, 3 }
      for _ = 1, 50 do
        local target = { position[1] + velocity[1] * DT, position[2] + velocity[2] * DT, position[3] + velocity[3] * DT }
        move(t, first, position, target, 0.18, velocity)
        move(t, second, position, target, 0.18, velocity)
        for _, field in ipairs({ 'x', 'y', 'z', 'vx', 'vy', 'vz', 'nx', 'ny', 'nz', 'speed', 'hit' }) do
          assert.are.equal(first[field], second[field])
        end
        position = { first.x, first.y, first.z }
        velocity = { first.vx, first.vy - 9.81 * DT, first.vz }
      end
    end)

    it('allocates nothing, and neither do the other queries', function()
      local function exercise(rounds)
        local x, y, z, vx, vy, vz = 8.5, 4, 8.5, 6, 0, 1.5
        for _ = 1, rounds do
          vy = vy - 9.81 * DT
          terrain.move_sphere(t, out, x, y, z, x + vx * DT, y + vy * DT, z + vz * DT, 0.18, vx, vy, vz)
          x, y, z, vx, vy, vz = out.x, out.y, out.z, out.vx, out.vy, out.vz
          if terrain.solid(t, x, y - 1, z) and terrain.height(t, x, z) and terrain.raycast(t, x, y, z, x + 4, y - 1, z) then
            vx = -vx
          end
          if x > 11 or x < 1 then
            vx = -vx
          end
          if z > 23 or z < 1 then
            vz = -vz
          end
        end
      end
      -- Measured in the interpreter: the compiler's own trace objects would
      -- otherwise be counted as garbage of the code under test.
      jit.off()
      exercise(2000)
      collectgarbage()
      collectgarbage('stop')
      local before = collectgarbage('count')
      exercise(20000)
      local after = collectgarbage('count')
      collectgarbage('restart')
      jit.on()
      assert.are.equal(before, after)
    end)
  end)
end)

describe('world with terrain', function()
  local function new_world(t)
    return world.new(settings.with().world, t)
  end

  local function body_fields(entity)
    local b = entity.body
    return { b.px, b.py, b.pz, b.vx, b.vy, b.vz, b.qx, b.qy, b.qz, b.qw, b.wx, b.wy, b.wz, b.thrust }
  end

  it('lands a falling vehicle on the terrain, not on the ground beneath it', function()
    local w = new_world(new_terrain())
    local quad = world.spawn(w, 'quad5', 8.5, 3, 8.5, 0, 1)
    for _ = 1, 240 do world.step(w, DT) end
    assert.is_near(2 + quad.radius, quad.body.py, 1e-4)
    assert.is_near(0, quad.body.vy, 1e-9)
  end)

  it('emits a crash event when the impact is harder than the vehicle takes', function()
    local w = new_world(new_terrain())
    local quad = world.spawn(w, 'quad5', 8.5, 2 + 12, 8.5, 0, 1)
    local crash
    for _ = 1, 480 do
      world.step(w, DT)
      for index = 1, w.event_count do
        crash = crash or w.events[index]
      end
      world.clear_events(w)
    end
    assert.is_table(crash)
    assert.are.equal('crash', crash.type)
    assert.are.equal(quad.id, crash.entity)
    assert.is_true(crash.speed > quad.crash_speed)
    assert.is_near(2 + quad.radius, quad.body.py, 1e-4)
  end)

  it('emits a crash event for flying into a wall', function()
    local w = new_world(new_terrain())
    local quad = world.spawn(w, 'quad5', 10, 4.5, 8.5, 0, 1)
    quad.body.vx = 20
    local crash
    for _ = 1, 30 do
      world.step(w, DT)
      crash = crash or w.events[1]
      world.clear_events(w)
    end
    assert.is_table(crash)
    assert.is_true(crash.speed > 15)
    assert.is_true(quad.body.px <= 12 - quad.radius + 1e-6)
  end)

  it('does not call a gentle touch a crash', function()
    local w = new_world(new_terrain())
    world.spawn(w, 'quad5', 8.5, 2.5, 8.5, 0, 1)
    for _ = 1, 240 do
      world.step(w, DT)
      assert.are.equal(0, w.event_count)
    end
  end)

  it('treats a terrain floor exactly like the flat ground', function()
    local on_ground = new_world()
    local on_terrain = new_world(new_terrain())
    local a = world.spawn(on_ground, 'quad5', 8.5, 6, 8.5, 0, 1)
    local b = world.spawn(on_terrain, 'quad5', 8.5, 8, 8.5, 0, 1)
    a.body.vx, b.body.vx = 2, 2
    local impact_a, impact_b = 0, 0
    for _ = 1, 360 do
      impact_a = math.max(impact_a, world.step_entity(on_ground, a, DT))
      impact_b = math.max(impact_b, world.step_entity(on_terrain, b, DT))
    end
    assert.is_true(impact_a > 5)
    assert.is_near(impact_a, impact_b, 1e-6)
    assert.is_near(a.body.px, b.body.px, 1e-6)
    assert.is_near(a.body.py + 2, b.body.py, 1e-6)
    assert.is_near(a.body.vx, b.body.vx, 1e-6)
    assert.is_true(math.abs(a.body.vx) < 0.01, 'friction never stopped the slide')
  end)

  it('changes nothing for a vehicle that stays clear of the terrain', function()
    local plain = new_world()
    local far = new_world(new_terrain(1, { x = 500, y = 8, z = 500 }))
    local a = world.spawn(plain, 'quad5', 0, 1, 0, 0, 1)
    local b = world.spawn(far, 'quad5', 0, 1, 0, 0, 1)
    for tick = 1, 600 do
      local throttle = tick < 300 and 0.7 or 0
      world.set_input(a, throttle, 0.2, -0.3, 0.1)
      world.set_input(b, throttle, 0.2, -0.3, 0.1)
      world.step(plain, DT)
      world.step(far, DT)
    end
    assert.are.same(body_fields(a), body_fields(b))
    assert.is_near(a.radius, a.body.py, 1e-9)
  end)

  it('is deterministic: the same inputs give the same flight into terrain', function()
    local function fly()
      local w = new_world(new_terrain())
      local quad = world.spawn(w, 'quad5', 3, 3, 12, 0, 1)
      for tick = 1, 720 do
        world.set_input(quad, 0.5 + 0.4 * math.sin(tick / 40), 0.6, -0.5, 0.2)
        world.step(w, DT)
        world.clear_events(w)
      end
      return body_fields(quad)
    end
    assert.are.same(fly(), fly())
  end)

  it('keeps step_entity free of events, so prediction can replay it', function()
    local w = new_world(new_terrain())
    local quad = world.spawn(w, 'quad5', 8.5, 2 + 12, 8.5, 0, 1)
    local hardest = 0
    for _ = 1, 480 do
      hardest = math.max(hardest, world.step_entity(w, quad, DT))
    end
    assert.is_true(hardest > quad.crash_speed)
    assert.are.equal(0, w.event_count)
    assert.are.equal(0, w.tick)
  end)

  it('reports the height of the surface under a point', function()
    local w = new_world(new_terrain())
    assert.are.equal(2, world.ground_height(w, 8.5, 8.5))
    assert.are.equal(7, world.ground_height(w, 12.5, 8.5))
    assert.are.equal(0, world.ground_height(w, -30, 8.5))
    assert.are.equal(0, world.ground_height(new_world(), 8.5, 8.5))
  end)
end)

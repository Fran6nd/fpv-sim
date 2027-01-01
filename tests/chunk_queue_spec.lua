local chunk_queue = require 'src.util.chunk_queue'

-- Runs the queue dry with an unlimited budget and returns the chunks in the
-- order they were handed out.
local function drain(queue)
  local chunks = {}
  chunk_queue.work(queue, math.huge, function() return 0 end, function(x0, y0, x1, y1)
    chunks[#chunks + 1] = { x0, y0, x1, y1 }
  end)
  return chunks
end

describe('chunk queue', function()
  it('covers every column exactly once', function()
    local size_x, size_y = 70, 45
    local covered = {}
    for _, chunk in ipairs(drain(chunk_queue.new(size_x, size_y, 32, 10, 10))) do
      for y = chunk[2], chunk[4] do
        for x = chunk[1], chunk[3] do
          local column = y * size_x + x
          assert.is_nil(covered[column])
          covered[column] = true
        end
      end
    end
    for column = 0, size_x * size_y - 1 do
      assert.is_true(covered[column])
    end
  end)

  it('cuts the chunks on the far edges short', function()
    local queue = chunk_queue.new(70, 45, 32, 0, 0)
    assert.are.equal(6, queue.total)
    local chunks = drain(queue)
    assert.are.same({ 0, 0, 31, 31 }, chunks[1])
    assert.are.same({ 64, 32, 69, 44 }, chunks[#chunks])
  end)

  it('makes one chunk of a map smaller than a chunk', function()
    assert.are.same({ { 0, 0, 4, 2 } }, drain(chunk_queue.new(5, 3, 32, 0, 0)))
  end)

  it('hands out the chunks nearest the focus first', function()
    local chunks = drain(chunk_queue.new(96, 96, 32, 80, 48))
    assert.are.same({ 64, 32, 95, 63 }, chunks[1])
    local previous = -1
    for _, chunk in ipairs(chunks) do
      local dx = (chunk[1] + chunk[3] + 1) / 2 - 80
      local dy = (chunk[2] + chunk[4] + 1) / 2 - 48
      local distance = dx * dx + dy * dy
      assert.is_true(distance >= previous)
      previous = distance
    end
  end)

  it('orders chunks at the same distance by row, then column', function()
    local chunks = drain(chunk_queue.new(64, 64, 32, 32, 32))
    assert.are.same({ { 0, 0, 31, 31 }, { 32, 0, 63, 31 }, { 0, 32, 31, 63 }, { 32, 32, 63, 63 } }, chunks)
  end)

  it('accepts a focus outside the map', function()
    local chunks = drain(chunk_queue.new(64, 64, 32, -500, 1000))
    assert.are.same({ 0, 32, 31, 63 }, chunks[1])
  end)

  it('stops building when the budget is spent and carries on next time', function()
    local queue = chunk_queue.new(128, 128, 32, 0, 0)
    local now, built = 0, 0
    local function clock() return now end
    local function build()
      built = built + 1
      now = now + 0.003
    end
    -- 3 ms a chunk against a 4 ms budget: two chunks per call.
    assert.are.equal(2, chunk_queue.work(queue, 0.004, clock, build))
    assert.are.equal(2, built)
    assert.is_false(chunk_queue.finished(queue))
    assert.are.equal(2 / 16, chunk_queue.progress(queue))
    local calls = 1
    while not chunk_queue.finished(queue) do
      assert.are.equal(2, chunk_queue.work(queue, 0.004, clock, build))
      calls = calls + 1
    end
    assert.are.equal(8, calls)
    assert.are.equal(16, built)
    assert.are.equal(1, chunk_queue.progress(queue))
  end)

  it('builds one chunk per call even when one alone overruns the budget', function()
    local queue = chunk_queue.new(64, 64, 32, 0, 0)
    local now = 0
    local function slow() now = now + 1 end
    for expected = 1, 4 do
      assert.are.equal(1, chunk_queue.work(queue, 0.004, function() return now end, slow))
      assert.are.equal(expected, queue.done)
    end
  end)

  it('does nothing once finished', function()
    local queue = chunk_queue.new(32, 32, 32, 0, 0)
    drain(queue)
    local called = false
    assert.are.equal(0, chunk_queue.work(queue, 1, function() return 0 end, function() called = true end))
    assert.is_false(called)
  end)

  it('splits a map into chunks whose meshes add up to the mesh of the whole', function()
    local voxel_mesh = require 'src.util.voxel_mesh'
    local voxels = require 'tests.support.voxels'

    -- Rectangles are stored as four corners, the second and fourth next to the first.
    local function area(mesh)
      local sum = 0
      for quad = 0, mesh.quad_count - 1 do
        local a, b, d = mesh.vertices[quad * 4], mesh.vertices[quad * 4 + 1], mesh.vertices[quad * 4 + 3]
        local width = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2)
        local height = math.sqrt((d.x - a.x) ^ 2 + (d.y - a.y) ^ 2 + (d.z - a.z) ^ 2)
        sum = sum + width * height
      end
      return sum
    end

    -- Steps and a pit: surfaces that cross the chunk borders.
    local map = voxels.grid(40, 24, 6, function(x, y, z)
      return z >= 1 + (x + y) % 4 and not (x > 12 and x < 20 and y > 5 and y < 19 and z < 5)
    end)
    local whole = area(voxel_mesh.from_map(map, 0.5, 0, 0, 39, 23))
    local parts = 0
    for _, chunk in ipairs(drain(chunk_queue.new(map.size_x, map.size_y, 16, 20, 12))) do
      parts = parts + area(voxel_mesh.from_map(map, 0.5, chunk[1], chunk[2], chunk[3], chunk[4]))
    end
    assert.is_true(whole > 0)
    assert.is_near(whole, parts, 1e-6)
  end)

  it('rejects sizes and a focus that make no sense', function()
    assert.has_error(function() chunk_queue.new(0, 64, 32, 0, 0) end)
    assert.has_error(function() chunk_queue.new(64, 6.5, 32, 0, 0) end)
    assert.has_error(function() chunk_queue.new(64, 64, 0, 0, 0) end)
    assert.has_error(function() chunk_queue.new(64, 64, 32, nil, 0) end)
    assert.has_error(function() chunk_queue.new(64, 64, 32, 0, 0 / 0) end)
  end)
end)

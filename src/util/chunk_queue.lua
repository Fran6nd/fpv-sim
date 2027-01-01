-- Splits the columns of a voxel map into square chunks and hands them out
-- nearest first, a time budget's worth per call, so a big map is meshed over
-- many frames instead of freezing one. Pure: the caller supplies the clock and
-- the function that builds a chunk.

local chunk_queue = {}

local floor = math.floor

local function whole(value)
  return type(value) == 'number' and value == floor(value)
end

local function nearest_first(a, b)
  if a.distance ~= b.distance then
    return a.distance < b.distance
  end
  if a.y0 ~= b.y0 then
    return a.y0 < b.y0
  end
  return a.x0 < b.x0
end

-- size_x, size_y: the map's columns. chunk: columns along a chunk's side; the
-- chunks on the far edges are smaller when the size is not a multiple of it.
-- focus_x, focus_y: the column to start from (it may lie outside the map);
-- chunks are handed out in order of the distance of their centre from it.
function chunk_queue.new(size_x, size_y, chunk, focus_x, focus_y)
  if not whole(size_x) or not whole(size_y) or size_x < 1 or size_y < 1 then
    error(('chunk queue: the map size must be whole and positive, got %s x %s'):format(
      tostring(size_x), tostring(size_y)), 2)
  end
  if not whole(chunk) or chunk < 1 then
    error(('chunk queue: the chunk size must be a whole number of columns, got %s'):format(tostring(chunk)), 2)
  end
  if type(focus_x) ~= 'number' or type(focus_y) ~= 'number' or focus_x ~= focus_x or focus_y ~= focus_y then
    error('chunk queue: the focus must be two numbers', 2)
  end

  local chunks = {}
  for y0 = 0, size_y - 1, chunk do
    for x0 = 0, size_x - 1, chunk do
      local x1 = math.min(x0 + chunk, size_x) - 1
      local y1 = math.min(y0 + chunk, size_y) - 1
      local dx = (x0 + x1 + 1) / 2 - focus_x
      local dy = (y0 + y1 + 1) / 2 - focus_y
      chunks[#chunks + 1] = { x0 = x0, y0 = y0, x1 = x1, y1 = y1, distance = dx * dx + dy * dy }
    end
  end
  table.sort(chunks, nearest_first)
  return { chunks = chunks, total = #chunks, done = 0 }
end

-- True once every chunk has been handed out.
function chunk_queue.finished(queue)
  return queue.done == queue.total
end

-- Fraction of the chunks handed out so far, 0..1.
function chunk_queue.progress(queue)
  return queue.done / queue.total
end

-- Hands chunks to build(x0, y0, x1, y1) (inclusive column ranges) until
-- `budget` seconds have passed on clock() or none is left. At least one chunk
-- is built per call while any remains, so the work always ends. Returns how
-- many were built.
function chunk_queue.work(queue, budget, clock, build)
  local built = 0
  local started = clock()
  while queue.done < queue.total do
    local chunk = queue.chunks[queue.done + 1]
    queue.done = queue.done + 1
    build(chunk.x0, chunk.y0, chunk.x1, chunk.y1)
    built = built + 1
    if clock() - started >= budget then
      break
    end
  end
  return built
end

return chunk_queue

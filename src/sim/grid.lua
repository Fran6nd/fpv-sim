-- Start-grid helpers shared by modes: which spawn slot a joining pilot gets.

local grid = {}

-- pilots: map of pilot records that each carry a `slot`. Returns the lowest slot
-- in 1..slot_count nobody holds; when all are taken, slots are shared round-robin.
function grid.free_slot(pilots, slot_count)
  local taken, pilot_count = {}, 0
  for _, pilot in pairs(pilots) do
    taken[pilot.slot] = true
    pilot_count = pilot_count + 1
  end
  for slot = 1, slot_count do
    if not taken[slot] then
      return slot
    end
  end
  return pilot_count % slot_count + 1
end

return grid

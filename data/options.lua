-- Pilot-adjustable options shown in the in-app setup screen (Tab). Each option
-- lists its choices; `default` names the choice used until the pilot picks one.
-- Extra fields on a choice are what the app reads when the choice is active.

local function degrees(first, last, step)
  local choices = {}
  for value = first, last, step do
    choices[#choices + 1] = { id = tostring(value), label = ('%d deg'):format(value), degrees = value }
  end
  return choices
end

return {
  {
    -- Takes effect the next time the pilot joins a game. Modes may restrict
    -- which vehicles they allow; a vehicle they do not allow becomes their default.
    key = 'vehicle',
    label = 'Vehicle (from next flight)',
    default = 'quad5',
    choices = {
      { id = 'quad5',    label = '5-inch freestyle', kind = 'quad5' },
      { id = 'avata2',   label = 'DJI Avata 2',      kind = 'avata2' },
      { id = 'ten_inch', label = '10-inch long range', kind = 'ten_inch' },
    },
  },
  {
    -- The mode of a solo flight; a server runs the mode it was started with.
    key = 'mode',
    label = 'Solo game mode',
    default = 'race',
    choices = {
      { id = 'race',     label = 'Gate race',       mode = 'race' },
      { id = 'delivery', label = 'Parcel delivery', mode = 'delivery' },
      { id = 'kamikaze', label = 'Kamikaze',        mode = 'kamikaze' },
    },
  },
  {
    -- The map of a solo flight; a server flies the map it was started with.
    -- Every map in assets/maps/ has a choice here and a placement in
    -- data/maps.lua.
    key = 'map',
    label = 'Solo map (from next flight)',
    default = 'mode',
    choices = {
      { id = 'mode',  label = "The mode's own" },
      { id = 'hills', label = 'Hills', map = 'hills' },
    },
  },
  {
    key = 'keyboard',
    label = 'Keyboard flying',
    default = 'simple',
    choices = {
      { id = 'simple', label = 'Simple (self-levelling)', simple = true },
      { id = 'acro',   label = 'Acro (direct sticks)',    simple = false },
    },
  },
  {
    key = 'video_format',
    label = 'Video format',
    default = '720p',
    choices = {
      { id = '720p',   label = '1280 x 720 (16:9)',  width = 1280, height = 720 },
      { id = '1080p',  label = '1920 x 1080 (16:9)', width = 1920, height = 1080 },
      { id = '720p43', label = '960 x 720 (4:3)',    width = 960,  height = 720 },
    },
  },
  {
    key = 'fov',
    label = 'Camera field of view',
    default = '120',
    choices = degrees(90, 150, 10),
  },
  {
    key = 'tilt',
    label = 'Camera tilt',
    default = '25',
    choices = degrees(0, 60, 5),
  },
  {
    key = 'osd',
    label = 'On-screen display',
    default = 'on',
    choices = {
      { id = 'on',  label = 'On',  enabled = true },
      { id = 'off', label = 'Off', enabled = false },
    },
  },
}

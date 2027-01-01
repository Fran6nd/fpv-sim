-- Heads-up display: text fixed in front of the camera. Modes and the app add
-- lines during a frame with hud:line(); draw() lays them out and empties the
-- list for the next frame.

local hud = {}

local DISTANCE = 1            -- metres in front of the camera
local MARGIN = 0.88           -- fraction of the half-view used before the edge
local LINE_HEIGHT = 0.055     -- fraction of the half-view height per line
local TEXT_COLOR = { 1, 1, 1 }
local SHADOW_COLOR = { 0, 0, 0 }
local SHADOW_OFFSET = 0.004

local Hud = {}
Hud.__index = Hud

function hud.new()
  return setmetatable({ lines = {}, count = 0, footer = {}, footer_count = 0 }, Hud)
end

-- Adds a line to the block at the top left.
function Hud:line(text)
  self.count = self.count + 1
  self.lines[self.count] = text
end

-- Adds a line to the block at the bottom left (flight telemetry).
function Hud:foot(text)
  self.footer_count = self.footer_count + 1
  self.footer[self.footer_count] = text
end

function Hud:clear()
  self.count = 0
  self.footer_count = 0
end

local function draw_text(pass, text, x, y, scale)
  pass:setColor(SHADOW_COLOR[1], SHADOW_COLOR[2], SHADOW_COLOR[3])
  pass:text(text, x + SHADOW_OFFSET, y - SHADOW_OFFSET, -DISTANCE, scale, 0, 0, 1, 0, 0, 'left', 'top')
  pass:setColor(TEXT_COLOR[1], TEXT_COLOR[2], TEXT_COLOR[3])
  pass:text(text, x, y, -DISTANCE * 0.999, scale, 0, 0, 1, 0, 0, 'left', 'top')
end

-- Draws the collected lines. The camera pose is given as position plus
-- angle/axis; half_width and half_height are the tangents of the view's half
-- angles, that is the visible half extents one metre ahead.
function Hud:draw(pass, x, y, z, angle, ax, ay, az, half_width, half_height)
  local left = -half_width * MARGIN * DISTANCE
  local top = half_height * MARGIN * DISTANCE
  local step = LINE_HEIGHT * half_height * 2 * DISTANCE
  local scale = step * 0.8

  pass:push()
  pass:translate(x, y, z)
  pass:rotate(angle, ax, ay, az)
  pass:setDepthTest('none')
  for index = 1, self.count do
    draw_text(pass, self.lines[index], left, top - (index - 1) * step, scale)
  end
  for index = 1, self.footer_count do
    draw_text(pass, self.footer[index], left, -top + (self.footer_count - index + 1) * step, scale)
  end
  pass:setDepthTest('gequal')
  pass:setColor(1, 1, 1)
  pass:pop()
  self:clear()
end

return hud

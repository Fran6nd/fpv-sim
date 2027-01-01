-- Draws the frontend's screens (ui/frontend.lua) from the view it describes:
-- the splash screen, and the list screens with their title, rows, text field,
-- messages and key hints. Draws only; every decision is the frontend's.
--
-- Like the HUD, a screen is laid out on a plane one metre in front of the
-- camera, so the same drawing serves the window, a goggles link and a headset.
-- Lengths below are in layout units: the view is 32 units wide.

local menu = {}

local DISTANCE = 1
local UNITS_ACROSS = 32

local BACKDROP = { 0.045, 0.06, 0.1 }
local BAND = { 0.07, 0.095, 0.15 }
local HIGHLIGHT = { 0.14, 0.2, 0.31 }
local FIELD = { 0.1, 0.14, 0.22 }
local ACCENT = { 1.0, 0.58, 0.16 }
local FRAME = { 0.78, 0.82, 0.88 }
local TONES = {
  normal = { 1, 1, 1 },
  dim = { 0.6, 0.67, 0.77 },
  warn = { 1.0, 0.8, 0.32 },
  error = { 1.0, 0.45, 0.4 },
}

local LEFT = -13
local DETAIL_LEFT = -4.5
local RIGHT = 14
local TITLE_DROP = 2.2          -- units below the top edge
local STATUS_DROP = 4.3
local ROWS_DROP = 6.4
local ROW_STEP = 1.3
local ROW_HEIGHT = 1.15
local TITLE_SCALE = 1.5
local ROW_SCALE = 0.72
local SMALL_SCALE = 0.55
local FOOTER_RISE = 1.1         -- units above the bottom edge
local NOTICE_RISE = 2.5
local CARET_PERIOD = 1.0        -- seconds per blink of the text caret

local LOGO_ARM = 0.78           -- motor distance from the centre, in logo sizes
local LOGO_PROP = 0.42
local LOGO_BLADE_SPEED = 9      -- rad/s the drawn propellers turn at
local FLAT_TURN = math.pi / 4

local function color(pass, rgb, alpha)
  pass:setColor(rgb[1], rgb[2], rgb[3], alpha or 1)
end

-- A layout: converts units to metres on the plane and draws the primitives
-- the screens are made of.
local Layout = {}
Layout.__index = Layout

local function new_layout(pass, half_width, half_height)
  local unit = half_width * 2 * DISTANCE / UNITS_ACROSS
  return setmetatable({
    pass = pass,
    unit = unit,
    top = half_height * DISTANCE / unit,
    alpha = 1,
  }, Layout)
end

function Layout:rect(x, y, width, height, rgb)
  color(self.pass, rgb, self.alpha)
  local unit = self.unit
  self.pass:plane(x * unit, y * unit, -DISTANCE, width * unit, height * unit)
end

-- halign: 'left', 'center' or 'right'. wrap: widest line in units, or nil.
function Layout:text(text, x, y, scale, rgb, halign, wrap)
  color(self.pass, rgb, self.alpha)
  local unit = self.unit
  self.pass:text(text, x * unit, y * unit, -DISTANCE, scale * unit, 0, 0, 1, 0,
    wrap and wrap / scale or 0, halign or 'left', 'middle')
end

function Layout:bar(x, y, length, thickness, turn, rgb)
  color(self.pass, rgb, self.alpha)
  local unit = self.unit
  self.pass:plane(x * unit, y * unit, -DISTANCE, length * unit, thickness * unit, turn, 0, 0, 1)
end

function Layout:ring(x, y, radius, rgb)
  color(self.pass, rgb, self.alpha)
  local unit = self.unit
  self.pass:circle(x * unit, y * unit, -DISTANCE, radius * unit, 0, 0, 1, 0, 'line')
end

function Layout:disc(x, y, radius, rgb)
  color(self.pass, rgb, self.alpha)
  local unit = self.unit
  self.pass:circle(x * unit, y * unit, -DISTANCE, radius * unit)
end

-- The emblem: a quadcopter seen from above, its propellers turning.
local function draw_logo(layout, x, y, size, time)
  local arm = size * LOGO_ARM
  local thickness = size * 0.13
  layout:bar(x, y, arm * 2 * math.sqrt(2), thickness, FLAT_TURN, FRAME)
  layout:bar(x, y, arm * 2 * math.sqrt(2), thickness, -FLAT_TURN, FRAME)
  for corner = 0, 3 do
    local px = x + arm * (corner % 2 == 0 and -1 or 1)
    local py = y + arm * (corner < 2 and 1 or -1)
    local spin = time * LOGO_BLADE_SPEED * (corner % 3 == 0 and 1 or -1)
    layout:bar(px, py, size * LOGO_PROP * 2, thickness * 0.5, spin, ACCENT)
    layout:ring(px, py, size * LOGO_PROP, ACCENT)
    layout:disc(px, py, size * 0.09, FRAME)
  end
  layout:rect(x, y, size * 0.46, size * 0.86, FRAME)
  layout:disc(x, y + size * 0.5, size * 0.13, ACCENT)
end

local function draw_backdrop(layout)
  layout:rect(0, 0, UNITS_ACROSS, layout.top * 2, BACKDROP)
end

local function draw_splash(layout, view)
  draw_backdrop(layout)
  layout.alpha = view.fade
  draw_logo(layout, 0, 2.6, 2.6, view.time)
  layout:text(view.name, 0, -2.6, 2.4, TONES.normal, 'center')
  layout:bar(0, -4.25, 9, 0.1, 0, ACCENT)
  layout:text(view.tagline, 0, -5.2, 0.75, TONES.dim, 'center')
  layout:text(view.version, 0, -layout.top + 2.2, SMALL_SCALE, TONES.dim, 'center')
  layout:text('press any key', 0, -layout.top + FOOTER_RISE, SMALL_SCALE, TONES.dim, 'center')
  layout.alpha = 1
end

local function draw_rows(layout, view)
  local y = layout.top - ROWS_DROP
  if view.first > 1 then
    layout:text('more above', RIGHT, y + ROW_STEP * 0.8, SMALL_SCALE, TONES.dim, 'right')
  end
  for index = view.first, view.last do
    local row = view.rows[index]
    local tone = TONES[row.tone or 'normal']
    if index == view.cursor then
      layout:rect((LEFT + RIGHT) * 0.5, y, RIGHT - LEFT + 1.6, ROW_HEIGHT, HIGHLIGHT)
      layout:rect(LEFT - 0.65, y, 0.18, ROW_HEIGHT, ACCENT)
    end
    if row.marked then
      layout:disc(LEFT - 1.3, y, 0.2, ACCENT)
    end
    layout:text(row.label, LEFT, y, ROW_SCALE, tone)
    layout:text(row.detail, DETAIL_LEFT, y, ROW_SCALE * 0.82, row.tone and tone or TONES.dim)
    y = y - ROW_STEP
  end
  if view.last < #view.rows then
    layout:text('more below', RIGHT, y + ROW_STEP * 0.2, SMALL_SCALE, TONES.dim, 'right')
  end
end

local function draw_field(layout, view)
  local y = layout.top - ROWS_DROP - 0.4
  local caret = view.time % CARET_PERIOD < CARET_PERIOD * 0.5 and '_' or ''
  layout:text(view.field.label, LEFT, y + 1.5, SMALL_SCALE, TONES.dim)
  layout:rect((LEFT + RIGHT) * 0.5, y, RIGHT - LEFT + 1.6, 1.7, FIELD)
  layout:rect(LEFT - 0.65, y, 0.18, 1.7, ACCENT)
  layout:text(view.field.text .. caret, LEFT, y, 0.95, TONES.normal)
end

local function draw_list(layout, view)
  draw_backdrop(layout)
  layout:rect(0, layout.top - TITLE_DROP, UNITS_ACROSS, 3.2, BAND)
  layout:rect(LEFT - 0.65, layout.top - TITLE_DROP, 0.18, 1.7, ACCENT)
  layout:text(view.title, LEFT, layout.top - TITLE_DROP, TITLE_SCALE, TONES.normal)
  if view.logo then
    draw_logo(layout, 10.2, -1.2, 2.3, view.time)
  end
  if view.status then
    layout:text(view.status.text, LEFT, layout.top - STATUS_DROP, SMALL_SCALE * 1.1,
      TONES[view.status.tone], 'left', RIGHT - LEFT)
  end
  draw_rows(layout, view)
  if view.field then
    draw_field(layout, view)
  end
  if view.notice then
    layout:text(view.notice.text, LEFT, -layout.top + NOTICE_RISE, SMALL_SCALE * 1.1,
      TONES[view.notice.tone], 'left', RIGHT - LEFT)
  end
  layout:text(view.footer, LEFT, -layout.top + FOOTER_RISE, SMALL_SCALE, TONES.dim)
  layout:text(view.version, RIGHT, -layout.top + FOOTER_RISE, SMALL_SCALE, TONES.dim, 'right')
end

local DRAWERS = { splash = draw_splash, list = draw_list }

-- Draws a frontend view. The camera pose is given as position plus
-- angle/axis; half_width and half_height are the tangents of the view's half
-- angles, as for the HUD.
function menu.draw(pass, view, x, y, z, angle, ax, ay, az, half_width, half_height)
  local draw = DRAWERS[view.kind]
  if not draw then
    error(("menu: no drawing for a view of kind '%s'"):format(tostring(view.kind)), 2)
  end
  pass:push()
  pass:translate(x, y, z)
  pass:rotate(angle, ax, ay, az)
  pass:setDepthTest('none')
  draw(new_layout(pass, half_width, half_height), view)
  pass:setDepthTest('gequal')
  pass:setColor(1, 1, 1)
  pass:pop()
end

return menu

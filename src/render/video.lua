-- The FPV video target: an offscreen image of fixed format that the camera view
-- is rendered into once per frame. Every consumer uses that one image: the
-- window shows it letterboxed, and it is the texture a goggles video link reads.
--
-- Ownership: this module creates the texture and pass and keeps them until the
-- format changes, when both are released and replaced. Consumers must fetch the
-- texture each frame with target:texture() and never keep it across frames.

local camera = require 'src.render.camera'

local video = {}

local NEAR_PLANE = 0.03
local FAR_PLANE = 0           -- infinite
local SAMPLES = 4
local SKY = { 0.53, 0.72, 0.9, 1 }

local Target = {}
Target.__index = Target

function video.new(width, height)
  local texture = lovr.graphics.newTexture(width, height, {
    usage = { 'render', 'sample', 'transfer' },
    mipmaps = false,
    label = 'fpv video',
  })
  local pass = lovr.graphics.newPass({ texture, depth = 'd32f', samples = SAMPLES })
  return setmetatable({
    width = width,
    height = height,
    aspect = width / height,
    image = texture,
    pass = pass,
  }, Target)
end

-- Starts a frame seen from the given camera pose with a horizontal field of
-- view in radians. Returns the pass to draw the world into.
function Target:begin(x, y, z, angle, ax, ay, az, horizontal_fov)
  local pass = self.pass
  local horizontal, vertical = camera.half_angles(horizontal_fov, self.aspect)
  pass:reset()
  pass:setClear(SKY)
  pass:setViewPose(1, x, y, z, angle, ax, ay, az)
  pass:setProjection(1, horizontal, horizontal, vertical, vertical, NEAR_PLANE, FAR_PLANE)
  return pass
end

-- Draws the finished image into the window pass, centred and letterboxed.
function Target:present(window)
  local width, height = window:getDimensions()
  local x, y, w, h = camera.letterbox(width, height, self.aspect)
  window:setViewport(x, y, w, h)
  window:fill(self.image)
end

function Target:texture()
  return self.image
end

-- Writes the most recently submitted frame to a PNG in the save directory.
function Target:save(filename)
  local blob = self.image:getPixels():encode()
  local ok, problem = lovr.filesystem.write(filename, blob)
  if not ok then
    error(("video: cannot write '%s': %s"):format(filename, tostring(problem)), 2)
  end
  return lovr.filesystem.getSaveDirectory() .. '/' .. filename
end

function Target:release()
  self.pass:release()
  self.image:release()
end

return video

-- Joystick access through the GLFW library LÖVR already links, used to read a
-- radio transmitter plugged in over USB. LÖVR has no joystick API of its own.
-- Client only: GLFW is not part of the headless server.

local ffi = require 'ffi'

ffi.cdef [[
  int glfwJoystickPresent(int jid);
  const float* glfwGetJoystickAxes(int jid, int* count);
  const char* glfwGetJoystickName(int jid);
]]

local joystick = {}

local LAST_JOYSTICK_ID = 15
local LIBRARY_NAMES = { 'glfw3', 'glfw.3', 'glfw' }

local axis_count = ffi.new('int[1]')

local function has_glfw(library)
  return pcall(function() return library.glfwJoystickPresent end)
end

-- GLFW is visible in the process symbol table on macOS and Linux; on Windows
-- it has to be opened by name.
local function open_library()
  if has_glfw(ffi.C) then
    return ffi.C
  end
  for _, name in ipairs(LIBRARY_NAMES) do
    local ok, library = pcall(ffi.load, name)
    if ok and has_glfw(library) then
      return library
    end
  end
  return nil
end

local glfw = open_library()

-- False when GLFW could not be reached, in which case no joystick can be read.
function joystick.available()
  return glfw ~= nil
end

-- Returns the id and name of the first connected joystick, or nil.
function joystick.find()
  if not glfw then
    return nil
  end
  for id = 0, LAST_JOYSTICK_ID do
    if glfw.glfwJoystickPresent(id) == 1 then
      local name = glfw.glfwGetJoystickName(id)
      return id, name ~= nil and ffi.string(name) or 'joystick'
    end
  end
  return nil
end

-- Copies the joystick's axis readings into `out` (1-based) and returns how many
-- there are. Returns 0 when the joystick has gone away.
function joystick.read_axes(id, out)
  local axes = glfw.glfwGetJoystickAxes(id, axis_count)
  if axes == nil then
    return 0
  end
  local count = axis_count[0]
  for index = 1, count do
    out[index] = axes[index - 1]
  end
  return count
end

return joystick

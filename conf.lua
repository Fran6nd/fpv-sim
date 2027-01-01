-- LÖVR configuration. Selects the module set by profile: the server profile
-- (FPV_PROFILE=server or --server) runs with no graphics, audio, headset or
-- window. The headset module is only loaded when --vr asks for it.

local args = require 'src.util.args'

local WINDOW_WIDTH = 1280
local WINDOW_HEIGHT = 720

function lovr.conf(t)
  local server = args.is_server(arg)

  t.identity = 'fpv_sim'
  t.modules.graphics = not server
  t.modules.audio = not server
  t.modules.headset = not server and args.has(arg, '--vr')

  if server then
    t.window = nil
  else
    t.window.title = 'FPV Sim'
    t.window.width = WINDOW_WIDTH
    t.window.height = WINDOW_HEIGHT
    t.window.resizable = true
  end
end

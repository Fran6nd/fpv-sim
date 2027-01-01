-- LAN discovery on real sockets: opens the native `udp` module (native/udp/)
-- and hands its sockets to the two ends in net/discovery.lua.
--
-- The module is part of the engine builds scripts/build-lovr.sh makes. An
-- engine without it still runs the game; both functions then return nil and
-- the reason, which the server logs and the client shows.

local discovery = require 'src.net.discovery'

local lan = {}

local function open_socket(options)
  local loaded, udp = pcall(require, 'udp')
  if not loaded then
    return nil, "this engine build has no 'udp' module (build it with scripts/build-lovr.sh)"
  end
  local opened, socket = pcall(udp.open, options)
  if not opened then
    return nil, tostring(socket)
  end
  return socket
end

-- Server side. settings: the `net.discovery` table of data/game.lua; info: a
-- function returning what the server announces (see discovery.announce).
-- Returns a responder to poll, or nil and why discovery is unavailable.
function lan.responder(settings, info)
  local socket, problem = open_socket({ port = settings.port, reuse = true })
  if not socket then
    return nil, problem
  end
  return discovery.responder({ socket = socket, info = info })
end

-- Client side. Returns a scanner to update, or nil and why discovery is
-- unavailable.
function lan.scanner(settings)
  local socket, problem = open_socket({ broadcast = true })
  if not socket then
    return nil, problem
  end
  return discovery.scanner({
    socket = socket,
    port = settings.port,
    interval = settings.probe_interval,
    expiry = settings.expiry,
  })
end

return lan

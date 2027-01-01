-- UDP transport over ENet (bundled with LÖVR). Gives the server and client the
-- small interface they are written against:
--
--   transport:poll()                     -> kind, peer, data   (nil when idle)
--                                           kind = 'connect' | 'disconnect' | 'receive'
--   transport:send(peer, data, reliable)
--   transport:flush()
--   transport:disconnect(peer)
--   transport:close()
--
-- Peers are small integers. Reliable messages use one channel, unreliable
-- (sequenced, latest-wins) messages another, so a resend never stalls snapshots.

local enet = require 'enet'

local transport = {}

local RELIABLE_CHANNEL = 0
local UNRELIABLE_CHANNEL = 1
local CHANNEL_COUNT = 2

local Transport = {}
Transport.__index = Transport

local function wrap(host)
  return setmetatable({ host = host, peers = {} }, Transport)
end

-- Server side: accept up to max_peers connections on a UDP port.
function transport.listen(port, max_peers)
  local host = enet.host_create(('*:%d'):format(port), max_peers, CHANNEL_COUNT)
  if not host then
    error(('transport: cannot listen on UDP port %d (already in use?)'):format(port), 2)
  end
  return wrap(host)
end

-- Client side: start connecting to 'host:port'. The 'connect' event arrives
-- through poll() once the server answers.
function transport.connect(address)
  local host = enet.host_create(nil, 1, CHANNEL_COUNT)
  if not host then
    error('transport: cannot create a client socket', 2)
  end
  local self = wrap(host)
  host:connect(address, CHANNEL_COUNT)
  return self
end

function Transport:poll()
  local event = self.host:service(0)
  if not event then
    return nil
  end
  local index = event.peer:index()
  if event.type == 'connect' then
    self.peers[index] = event.peer
  elseif event.type == 'disconnect' then
    self.peers[index] = nil
  end
  return event.type, index, event.data
end

function Transport:send(peer, data, reliable)
  local target = self.peers[peer]
  if not target then
    return
  end
  if reliable then
    target:send(data, RELIABLE_CHANNEL, 'reliable')
  else
    target:send(data, UNRELIABLE_CHANNEL, 'unreliable')
  end
end

function Transport:flush()
  self.host:flush()
end

-- Closes the connection after any queued reliable messages have gone out.
function Transport:disconnect(peer)
  local target = self.peers[peer]
  if target then
    target:disconnect_later()
  end
end

function Transport:close()
  for _, peer in pairs(self.peers) do
    peer:disconnect_now()
  end
  self.peers = {}
  self.host:flush()
  self.host:destroy()
end

return transport

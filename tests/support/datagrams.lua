-- In-memory datagram network for specs: sockets with the interface of the
-- native `udp` module (see src/net/discovery.lua) that deliver to each other by
-- address. A send to the broadcast address reaches every socket bound to the port.

local datagrams = {}

local BROADCAST = '255.255.255.255'

local Socket = {}
Socket.__index = Socket

function datagrams.network()
  return { sockets = {}, sent = 0 }
end

-- Adds a socket at host:port to the network.
function datagrams.socket(network, host, port)
  local socket = setmetatable({
    network = network, host = host, port = port, inbox = {}, closed = false, failing = nil,
  }, Socket)
  network.sockets[#network.sockets + 1] = socket
  return socket
end

function Socket:send(data, host, port)
  if self.failing then
    return nil, self.failing
  end
  self.network.sent = self.network.sent + 1
  for _, other in ipairs(self.network.sockets) do
    if not other.closed and other.port == port and (host == BROADCAST or other.host == host) then
      other.inbox[#other.inbox + 1] = { data, self.host, self.port }
    end
  end
  return true
end

function Socket:receive()
  local datagram = table.remove(self.inbox, 1)
  if not datagram then
    return nil
  end
  return datagram[1], datagram[2], datagram[3]
end

function Socket:close()
  self.closed = true
end

return datagrams

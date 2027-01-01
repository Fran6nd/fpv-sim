-- In-memory transport pair for specs: what one end sends the other receives.
-- Implements the interface of src/net/transport.lua. Unreliable packets can be
-- dropped on demand to exercise loss handling.

local loopback = {}

local End = {}
End.__index = End

local function new_end()
  return setmetatable({ inbox = {}, other = nil, peer_id = 1, drop_unreliable = false, closed = false }, End)
end

-- Returns server_end, client_end, already connected to each other.
function loopback.pair()
  local server, client = new_end(), new_end()
  server.other, client.other = client, server
  server.inbox[1] = { 'connect', 1 }
  client.inbox[1] = { 'connect', 1 }
  return server, client
end

function End:poll()
  local event = table.remove(self.inbox, 1)
  if not event then
    return nil
  end
  return event[1], event[2], event[3]
end

function End:send(_, data, reliable)
  if self.closed or self.other.closed then
    return
  end
  if not reliable and self.drop_unreliable then
    return
  end
  local inbox = self.other.inbox
  inbox[#inbox + 1] = { 'receive', self.other.peer_id, data }
end

function End:flush()
end

function End:disconnect()
  self:close()
end

function End:close()
  if self.closed then
    return
  end
  self.closed = true
  local inbox = self.other.inbox
  inbox[#inbox + 1] = { 'disconnect', self.other.peer_id }
end

return loopback

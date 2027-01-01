-- Server addresses as players type them: HOST or HOST:PORT, where HOST is a
-- DNS name or an IPv4 address. Used by --connect and the direct-connect screen.

local address = {}

local MAX_HOST_LENGTH = 253
local MAX_PORT = 65535

-- Splits 'HOST' or 'HOST:PORT'. Returns host, port (default_port when the text
-- names none), or nil and what is wrong with the text.
function address.parse(text, default_port)
  if type(text) ~= 'string' or text == '' then
    return nil, 'enter a host name or an IP address'
  end
  local host, port_text = text:match('^([^:]*):(.*)$')
  if not host then
    host = text
  end
  if host == '' or #host > MAX_HOST_LENGTH or not host:match('^[%w%.%-]+$') then
    return nil, ("'%s' is not a host name or an IPv4 address"):format(host)
  end
  if port_text == nil then
    return host, default_port
  end
  local port = port_text:match('^%d+$') and tonumber(port_text)
  if not port or port < 1 or port > MAX_PORT then
    return nil, ("'%s' is not a port from 1 to %d"):format(port_text, MAX_PORT)
  end
  return host, port
end

-- The 'HOST:PORT' form the transport connects to.
function address.format(host, port)
  return ('%s:%d'):format(host, port)
end

return address

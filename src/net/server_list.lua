-- The published list of public servers: a JSON document the release pipeline
-- publishes and the client downloads (URL in data/servers.lua). This module
-- checks and reads the document and rates each server's version against the
-- client's. Downloading is the caller's business.
--
-- Document (data/servers.example.json is a complete sample):
--
--   {
--     "version": "2027.03.14.2",        the list's own release, YYYY.MM.DD.n
--     "servers": [
--       {
--         "name": "Gate race",          shown to players, 1..48 bytes
--         "host": "play.example.org",   DNS name or IPv4 address
--         "port": 47420,                UDP port, 1..65535
--         "region": "eu-west",          optional, free text up to 24 bytes
--         "players": 3,                 pilots connected when published
--         "max_players": 16,            at least 1, never below "players"
--         "mode": "race",               game mode id the server runs
--         "map": "hills",               name of the map it flies on
--         "version": "2027.03.14.1"     the server's release, YYYY.MM.DD.n
--       }
--     ]
--   }
--
-- Members this reader does not know are ignored, so the pipeline may add some
-- without breaking clients already released. A member with the wrong type or
-- an out-of-range value rejects the whole document.
--
-- Compatibility rule: a server is compatible with a client when both were
-- released on the same day (same YYYY.MM.DD); the build number n only tells
-- builds of one day apart and does not affect compatibility. A server released
-- on an earlier day is 'older', on a later day 'newer'. A development build
-- (suffix '-dev') is rated by its date like any other. The rating is advice
-- shown in the list: the join itself is decided by the wire protocol version
-- the server checks (net/protocol.lua).

local json = require 'src.util.json'
local version = require 'src.util.version'

local server_list = {}

local MAX_NAME_LENGTH = 48
local MAX_LABEL_LENGTH = 24
local MAX_HOST_LENGTH = 253
local MAX_PORT = 65535

local function fail(where, message)
  error(('server list: %s %s'):format(where, message), 0)
end

local function text_field(where, entry, field, max_length)
  local value = entry[field]
  if type(value) ~= 'string' or value == '' or #value > max_length then
    fail(where, ("'%s' must be a string of 1 to %d bytes"):format(field, max_length))
  end
  if value:find('[%z\1-\31\127]') then
    fail(where, ("'%s' contains control characters"):format(field))
  end
  return value
end

local function whole_field(where, entry, field, low, high)
  local value = entry[field]
  if type(value) ~= 'number' or value ~= math.floor(value) or value < low or value > high then
    fail(where, ("'%s' must be a whole number from %d to %d"):format(field, low, high))
  end
  return value
end

local function version_field(where, entry)
  local value = entry.version
  local parts, problem = version.parse(value)
  if not parts or parts.dev then
    fail(where, ("'version' must be of the shape YYYY.MM.DD.n (%s)"):format(problem or 'development build'))
  end
  return value
end

local function host_field(where, entry)
  local host = text_field(where, entry, 'host', MAX_HOST_LENGTH)
  if not host:match('^[%w%.%-]+$') then
    fail(where, "'host' must be a DNS name or an IPv4 address")
  end
  return host
end

local function read_server(where, entry)
  if not json.is_object(entry) then
    fail(where, 'must be an object')
  end
  local server = {
    name = text_field(where, entry, 'name', MAX_NAME_LENGTH),
    host = host_field(where, entry),
    port = whole_field(where, entry, 'port', 1, MAX_PORT),
    region = nil,
    max_players = whole_field(where, entry, 'max_players', 1, MAX_PORT),
    mode = text_field(where, entry, 'mode', MAX_LABEL_LENGTH),
    map = text_field(where, entry, 'map', MAX_LABEL_LENGTH),
    version = version_field(where, entry),
  }
  server.players = whole_field(where, entry, 'players', 0, server.max_players)
  if entry.region ~= nil and entry.region ~= json.null then
    server.region = text_field(where, entry, 'region', MAX_LABEL_LENGTH)
  end
  server.address = ('%s:%d'):format(server.host, server.port)
  return server
end

-- Reads a servers.json document. Returns { version, servers = { ... } } with
-- each server as { name, host, port, address, region, players, max_players,
-- mode, map, version }. Raises with the offending member named.
function server_list.parse(text)
  local ok, document = pcall(json.decode, text)
  if not ok then
    error(('server list: not valid JSON (%s)'):format(tostring(document)), 0)
  end
  if not json.is_object(document) then
    fail('document', 'must be an object')
  end
  local list = { version = version_field('document', document), servers = {} }
  if not json.is_array(document.servers) then
    fail('document', "'servers' must be an array")
  end
  for index, entry in ipairs(document.servers) do
    list.servers[index] = read_server(('server %d'):format(index), entry)
  end
  return list
end

-- Rates a server's version against the client's (see the rule above).
-- Returns 'compatible', 'older' or 'newer', or 'unknown' when the server's
-- version is not a version at all (a LAN server may announce anything).
function server_list.compatibility(server_version, client_version)
  if not version.parse(server_version) then
    return 'unknown'
  end
  if version.same_day(server_version, client_version) then
    return 'compatible'
  end
  return version.compare(server_version, client_version) < 0 and 'older' or 'newer'
end

return server_list

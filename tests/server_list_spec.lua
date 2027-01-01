local server_list = require 'src.net.server_list'

local function read(path)
  local file = assert(io.open(path, 'rb'))
  local text = file:read('*a')
  file:close()
  return text
end

local function server(overrides)
  local fields = {
    name = '"Hills"', host = '"play.example.org"', port = '47420', region = '"eu-west"', players = '3',
    max_players = '16', mode = '"race"', map = '"hills"', version = '"2027.03.14.1"',
  }
  for key, value in pairs(overrides or {}) do
    fields[key] = value ~= false and value or nil
  end
  local members = {}
  for _, key in ipairs({ 'name', 'host', 'port', 'region', 'players', 'max_players', 'mode', 'map', 'version' }) do
    if fields[key] then
      members[#members + 1] = ('"%s": %s'):format(key, fields[key])
    end
  end
  return '{' .. table.concat(members, ', ') .. '}'
end

local function document(servers, list_version)
  return ('{"version": %s, "servers": [%s]}'):format(list_version or '"2027.03.14.2"', table.concat(servers, ', '))
end

describe('server list', function()
  it('reads a valid document', function()
    local list = server_list.parse(document({ server(), server({ name = '"Other"', region = false, players = '0' }) }))
    assert.are.equal('2027.03.14.2', list.version)
    assert.are.equal(2, #list.servers)
    assert.are.same({
      name = 'Hills', host = 'play.example.org', port = 47420, address = 'play.example.org:47420',
      region = 'eu-west', players = 3, max_players = 16, mode = 'race', map = 'hills', version = '2027.03.14.1',
    }, list.servers[1])
    assert.is_nil(list.servers[2].region)
  end)

  it('reads an empty list, a null region and members it does not know', function()
    assert.are.equal(0, #server_list.parse(document({})).servers)
    assert.is_nil(server_list.parse(document({ server({ region = 'null' }) })).servers[1].region)
    local text = '{"version": "2027.03.14.2", "generated": "later", "servers": [' ..
      server():sub(1, -2) .. ', "ping_hint": 12}]}'
    assert.are.equal('Hills', server_list.parse(text).servers[1].name)
  end)

  it('reads the example the release pipeline models its document on', function()
    local list = server_list.parse(read('data/servers.example.json'))
    assert.is_true(#list.servers >= 2)
    assert.is_string(list.version)
  end)

  it('rejects malformed documents, naming what is wrong', function()
    local function refuses(text, expected)
      local ok, problem = pcall(server_list.parse, text)
      assert.is_false(ok, 'accepted: ' .. text)
      assert.matches('server list:', problem, 1, true)
      assert.matches(expected, problem, 1, true)
    end
    refuses('not json', 'not valid JSON')
    refuses('{"version": "2027.03.14.2", "servers": [', 'not valid JSON')
    refuses('[]', 'must be an object')
    refuses('"2027.03.14.2"', 'must be an object')
    refuses('{"servers": []}', "'version'")
    refuses(document({}, '"v3"'), "'version'")
    refuses(document({}, '"2027.03.14.2-dev"'), "'version'")
    refuses(document({}, '20270314'), "'version'")
    refuses('{"version": "2027.03.14.2"}', "'servers' must be an array")
    refuses('{"version": "2027.03.14.2", "servers": {"a": 1}}', "'servers' must be an array")
    refuses('{"version": "2027.03.14.2", "servers": null}', "'servers' must be an array")
    refuses(document({ '"play.example.org"' }), 'server 1 must be an object')
    refuses(document({ server(), 'null' }), 'server 2 must be an object')
    refuses(document({ server({ name = false }) }), "'name'")
    refuses(document({ server({ name = '""' }) }), "'name'")
    refuses(document({ server({ name = '"' .. ('x'):rep(49) .. '"' }) }), "'name'")
    refuses(document({ server({ name = [["two\nlines"]] }) }), 'control characters')
    refuses(document({ server({ host = '"bad host"' }) }), "'host'")
    refuses(document({ server({ host = '"a:b"' }) }), "'host'")
    refuses(document({ server({ port = '"47420"' }) }), "'port'")
    refuses(document({ server({ port = '0' }) }), "'port'")
    refuses(document({ server({ port = '70000' }) }), "'port'")
    refuses(document({ server({ port = '47420.5' }) }), "'port'")
    refuses(document({ server({ players = '-1' }) }), "'players'")
    refuses(document({ server({ players = '17' }) }), "'players'")
    refuses(document({ server({ max_players = '0' }) }), "'max_players'")
    refuses(document({ server({ mode = 'true' }) }), "'mode'")
    refuses(document({ server({ map = false }) }), "'map'")
    refuses(document({ server({ region = '7' }) }), "'region'")
    refuses(document({ server({ version = '"1.2.3"' }) }), "'version'")
    refuses(document({ server({ version = false }) }), "'version'")
  end)

  it('rates a server released the same day as compatible, whatever the build', function()
    assert.are.equal('compatible', server_list.compatibility('2027.03.14.0', '2027.03.14.5'))
    assert.are.equal('compatible', server_list.compatibility('2027.03.14.9', '2027.03.14.0'))
    assert.are.equal('compatible', server_list.compatibility('2027.03.14.1', '2027.03.14.0-dev'))
  end)

  it('flags servers released on another day as older or newer', function()
    assert.are.equal('older', server_list.compatibility('2027.03.13.9', '2027.03.14.0'))
    assert.are.equal('older', server_list.compatibility('2026.12.31.0', '2027.01.01.0'))
    assert.are.equal('newer', server_list.compatibility('2027.03.15.0', '2027.03.14.9'))
    assert.are.equal('newer', server_list.compatibility('2027.04.01.0', '2027.03.31.0-dev'))
  end)

  it('rates a version it cannot read as unknown instead of failing', function()
    assert.are.equal('unknown', server_list.compatibility('custom build', '2027.03.14.0'))
    assert.are.equal('unknown', server_list.compatibility('', '2027.03.14.0'))
  end)
end)

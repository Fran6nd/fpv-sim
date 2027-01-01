local datagrams = require 'tests.support.datagrams'
local discovery = require 'src.net.discovery'

local DISCOVERY_PORT = 47421

local function info(overrides)
  local announced = {
    name = 'Garage', port = 47420, mode = 'race', map = 'hills', players = 2, max_players = 16,
    version = '2027.03.14.2',
  }
  for key, value in pairs(overrides or {}) do
    announced[key] = value
  end
  return announced
end

describe('discovery protocol', function()
  it('round-trips a probe', function()
    assert.are.same({ type = discovery.PROBE }, discovery.decode(discovery.probe()))
  end)

  it('round-trips an announcement', function()
    local message = discovery.decode(discovery.announce(info()))
    assert.are.equal(discovery.ANNOUNCE, message.type)
    message.type = nil
    assert.are.same(info(), message)
  end)

  it('refuses datagrams that are not discovery messages of this version', function()
    local probe, announce = discovery.probe(), discovery.announce(info())
    for _, data in ipairs({
      '', 'FPV', 'HTTP/1.1 200 OK', 'FPVD', 'FPVD\9\1', 'FPVD\1\2', probe .. 'x', announce .. 'x',
      announce:sub(1, -2), announce:sub(1, 8),
    }) do
      assert.has_error(function() discovery.decode(data) end)
    end
    assert.has_error(function() discovery.decode(nil) end)
  end)

  it('refuses to announce fields the wire cannot carry', function()
    assert.has_error(function() discovery.announce(info({ name = ('x'):rep(256) })) end)
    assert.has_error(function() discovery.announce(info({ map = false })) end)
    assert.has_error(function() discovery.announce(info({ port = 70000 })) end)
  end)
end)

describe('discovery over a network', function()
  local network, scanner_socket, scanner

  local function add_server(host, overrides)
    local announced = info(overrides)
    local responder = discovery.responder({
      socket = datagrams.socket(network, host, DISCOVERY_PORT),
      info = function() return announced end,
    })
    return responder, announced
  end

  before_each(function()
    network = datagrams.network()
    scanner_socket = datagrams.socket(network, '192.168.1.5', 50000)
    scanner = discovery.scanner({ socket = scanner_socket, port = DISCOVERY_PORT, interval = 1, expiry = 3.5 })
  end)

  it('finds every server that answers the broadcast probe', function()
    local first = add_server('192.168.1.20', { name = 'Garage' })
    local second = add_server('192.168.1.11', { name = 'Attic', port = 5000, mode = 'delivery' })
    scanner:update(0)
    assert.are.equal(1, first:poll())
    assert.are.equal(1, second:poll())
    scanner:update(0.1)

    local servers = scanner:servers()
    assert.are.equal(2, #servers)
    assert.are.equal('192.168.1.11:5000', servers[1].address)
    assert.are.equal('Attic', servers[1].name)
    assert.are.equal('delivery', servers[1].mode)
    assert.are.equal('192.168.1.20:47420', servers[2].address)
    assert.are.equal('192.168.1.20', servers[2].host)
    assert.are.equal(2, servers[2].players)
    assert.are.equal(16, servers[2].max_players)
    assert.are.equal('hills', servers[2].map)
    assert.are.equal('2027.03.14.2', servers[2].version)
  end)

  it('probes once per interval and keeps a server up to date', function()
    local responder, announced = add_server('192.168.1.20')
    scanner:update(0)
    assert.are.equal(1, network.sent)
    scanner:update(0.5)
    assert.are.equal(1, network.sent)
    responder:poll()
    scanner:update(0.5)
    assert.are.equal(3, network.sent)

    announced.players = 7
    responder:poll()
    scanner:update(0.1)
    assert.are.equal(1, #scanner:servers())
    assert.are.equal(7, scanner:servers()[1].players)
  end)

  it('forgets a server that stops answering', function()
    local responder = add_server('192.168.1.20')
    scanner:update(0)
    responder:poll()
    scanner:update(0.1)
    assert.are.equal(1, #scanner:servers())
    responder:close()
    for _ = 1, 3 do
      scanner:update(1)
    end
    assert.are.equal(1, #scanner:servers())
    scanner:update(1)
    assert.are.equal(0, #scanner:servers())
  end)

  it('ignores stray datagrams on both ends', function()
    local responder = add_server('192.168.1.20')
    local stranger = datagrams.socket(network, '192.168.1.66', 40000)
    stranger:send('GET / HTTP/1.1', '192.168.1.20', DISCOVERY_PORT)
    stranger:send(discovery.announce(info()), '192.168.1.20', DISCOVERY_PORT)
    assert.are.equal(0, responder:poll())
    assert.is_nil(stranger:receive())

    stranger:send('garbage', '192.168.1.5', 50000)
    stranger:send(discovery.probe(), '192.168.1.5', 50000)
    scanner:update(0)
    assert.are.equal(0, #scanner:servers())
  end)

  it('reports a probe it could not send, and recovers', function()
    scanner_socket.failing = 'network is unreachable'
    scanner:update(0)
    assert.are.equal('network is unreachable', scanner.problem)
    scanner_socket.failing = nil
    scanner:update(1)
    assert.is_nil(scanner.problem)
  end)

  it('closes its socket', function()
    scanner:close()
    assert.is_true(scanner_socket.closed)
  end)

  it('needs its settings', function()
    assert.has_error(function() discovery.scanner({ socket = scanner_socket }) end)
    assert.has_error(function() discovery.responder({ socket = scanner_socket }) end)
  end)
end)

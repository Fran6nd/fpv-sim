-- Server and client talking over an in-memory link: joining, replication,
-- prediction, loss, malformed traffic.

local client = require 'src.net.client'
local loopback = require 'tests.support.loopback'
local protocol = require 'src.net.protocol'
local server = require 'src.net.server'
local session = require 'src.sim.session'
local settings = require 'tests.support.settings'
local world = require 'src.sim.world'

local log = require 'src.util.log'

describe('client and server', function()
  local game_settings, host, links

  setup(function() log.set_level('error') end)
  teardown(function() log.set_level('info') end)

  before_each(function()
    game_settings = settings.with({ max_players = 2 })
    host = nil
    links = {}
  end)

  -- The server polls one transport; this fans several loopback links into it,
  -- giving each its own peer number.
  local function hub()
    local fan = {}
    function fan:poll()
      for peer, link in ipairs(links) do
        local kind, _, data = link.server_end:poll()
        if kind then
          return kind, peer, data
        end
      end
      return nil
    end
    function fan:send(peer, data, reliable) links[peer].server_end:send(1, data, reliable) end
    function fan:flush() end
    function fan:disconnect(peer) links[peer].server_end:close() end
    function fan:close() for _, link in ipairs(links) do link.server_end:close() end end
    return fan
  end

  local function start_server(mode)
    host = server.new({
      session = session.new({ mode = mode or 'race', settings = game_settings }),
      transport = hub(),
      settings = game_settings,
    })
  end

  local function connect(name, vehicle)
    local server_end, client_end = loopback.pair()
    links[#links + 1] = { server_end = server_end, client_end = client_end }
    return client.new({ transport = client_end, name = name, vehicle = vehicle or 'quad5', settings = game_settings }),
      links[#links]
  end

  -- One simulated tick everywhere: clients poll and send input, the server
  -- polls and steps.
  local function tick(clients, inputs)
    for index, c in ipairs(clients) do
      c:poll(1 / game_settings.tick_rate)
      local input = inputs and inputs[index] or { 0, 0, 0, 0 }
      c:tick(input[1], input[2], input[3], input[4])
    end
    host:poll()
    host:tick()
  end

  local function run(clients, ticks, inputs)
    for _ = 1, ticks do tick(clients, inputs) end
    for _, c in ipairs(clients) do c:poll(0) end
  end

  it('joins: the client learns its player, the mode and the world', function()
    start_server()
    local c = connect('ann', 'avata2')
    assert.are.equal('connecting', c.status)
    run({ c }, 6)
    assert.are.equal('joined', c.status)
    assert.are.equal(1, c.player)
    assert.are.equal('race', c.mode.id)
    assert.is_false(c.ctx.authoritative)
    assert.are.equal(1, c.ctx.local_player)
    assert.are.equal('countdown', c.ctx.state.phase)
    local vehicle = world.vehicle_of(c.world, c.player)
    assert.are.equal('avata2', vehicle.kind)
    assert.are.equal(1, host:player_count())
  end)

  it('keeps the predicted vehicle in step with the server while flying', function()
    start_server('delivery')
    local c = connect('ann')
    run({ c }, 6)
    run({ c }, 240, { { 0.8, 0.2, 0.3, 0.1 } })

    local mine = world.vehicle_of(c.world, c.player).body
    local theirs = world.vehicle_of(host.session.world, c.player).body
    assert.is_true(theirs.py > 2, 'the server never flew the vehicle')
    local gap = math.sqrt((mine.px - theirs.px) ^ 2 + (mine.py - theirs.py) ^ 2 + (mine.pz - theirs.pz) ^ 2)
    local speed = math.sqrt(theirs.vx ^ 2 + theirs.vy ^ 2 + theirs.vz ^ 2)
    assert.is_true(gap < speed * 4 / game_settings.tick_rate + 0.01,
      ('prediction is %.3f m from the server at %.1f m/s'):format(gap, speed))
  end)

  it('has nothing left to replay once the server has caught up', function()
    start_server('delivery')
    local c = connect('ann')
    run({ c }, 6)
    run({ c }, 60, { { 0.6, 0, 0, 0 } })
    assert.is_true(#c.pending <= game_settings.net.snapshot_every + 2)
  end)

  it('shows each client the other player, interpolated between snapshots', function()
    start_server('delivery')
    local ann, bob = connect('ann'), connect('bob')
    run({ ann, bob }, 6)
    run({ ann, bob }, 120, { { 0.9, 0, 0.2, 0 }, { 0, 0, 0, 0 } })

    local remote = world.vehicle_of(bob.world, ann.player)
    assert.is_table(remote)
    assert.are.equal(ann.player, remote.owner)
    local server_side = world.vehicle_of(host.session.world, ann.player).body
    assert.is_true(math.abs(remote.body.py - server_side.py) < 0.5)

    local from = bob.previous.by_id[remote.id].body
    bob.since_snapshot = bob.snapshot_interval / 2
    local _, y = bob:pose(remote)
    local low, high = math.min(from.py, remote.body.py), math.max(from.py, remote.body.py)
    assert.is_true(y >= low and y <= high)
    bob.since_snapshot = bob.snapshot_interval * 10
    _, y = bob:pose(remote)
    assert.are.equal(remote.body.py, y)
  end)

  it('survives losing snapshots and inputs, then converges again', function()
    start_server('delivery')
    local c, link = connect('ann')
    run({ c }, 6)
    run({ c }, 60, { { 0.7, 0.1, 0.1, 0 } })

    link.server_end.drop_unreliable = true
    link.client_end.drop_unreliable = true
    run({ c }, 90, { { 0.7, 0.1, 0.1, 0 } })
    link.server_end.drop_unreliable = false
    link.client_end.drop_unreliable = false
    run({ c }, 120, { { 0.7, 0.1, 0.1, 0 } })

    assert.are.equal('joined', c.status)
    local mine = world.vehicle_of(c.world, c.player).body
    local theirs = world.vehicle_of(host.session.world, c.player).body
    local gap = math.sqrt((mine.px - theirs.px) ^ 2 + (mine.py - theirs.py) ^ 2 + (mine.pz - theirs.pz) ^ 2)
    local speed = math.sqrt(theirs.vx ^ 2 + theirs.vy ^ 2 + theirs.vz ^ 2)
    assert.is_true(gap < speed * 4 / game_settings.tick_rate + 0.05,
      ('after loss, prediction is %.3f m from the server'):format(gap))
  end)

  it('sends full snapshots again when the client falls out of the delta window', function()
    game_settings = settings.with({ max_players = 2, net = { snapshot_history = 4 } })
    start_server('delivery')
    local c, link = connect('ann')
    run({ c }, 6)
    link.server_end.drop_unreliable = true
    run({ c }, 60)
    link.server_end.drop_unreliable = false
    local stale = c.current.tick
    run({ c }, 10)
    assert.is_true(c.current.tick > stale)
  end)

  it('replicates mode state changes reliably', function()
    start_server('race')
    local c = connect('ann')
    run({ c }, 6)
    assert.are.equal('countdown', c.ctx.state.phase)
    run({ c }, game_settings.tick_rate * 3 + 10)
    assert.are.equal('racing', c.ctx.state.phase)
    assert.are.same(host.session.ctx.state, c.ctx.state)
  end)

  it('turns away clients when full or speaking another protocol version', function()
    start_server()
    local ann, bob, cat = connect('ann'), connect('bob'), connect('cat')
    run({ ann, bob, cat }, 6)
    assert.are.equal('joined', ann.status)
    assert.are.equal('joined', bob.status)
    assert.are.equal('rejected', cat.status)
    assert.matches('full', cat.reason, 1, true)
    assert.are.equal(2, host:player_count())

    local saved = protocol.VERSION
    protocol.VERSION = saved + 1
    local old_hello = protocol.hello('dan', 'quad5')
    protocol.VERSION = saved
    local server_end, client_end = loopback.pair()
    links[#links + 1] = { server_end = server_end, client_end = client_end }
    client_end:poll()
    client_end:send(1, old_hello, true)
    host:poll()
    local _, _, answer = client_end:poll()
    assert.are.equal(protocol.REJECT, protocol.decode(answer).type)
  end)

  it('drops a client that sends garbage, without disturbing the others', function()
    start_server()
    local ann, bob = connect('ann'), connect('bob')
    run({ ann, bob }, 6)
    links[2].client_end:send(1, '\4\1\2', true)
    run({ ann }, 4)
    bob:poll(0)
    assert.are.equal(1, host:player_count())
    assert.are.equal('disconnected', bob.status)
    assert.are.equal('joined', ann.status)
    assert.is_nil(world.vehicle_of(host.session.world, bob.player))
  end)

  it('refuses gameplay messages from a client that never said hello', function()
    start_server()
    local server_end, client_end = loopback.pair()
    links[#links + 1] = { server_end = server_end, client_end = client_end }
    local inputs = { { seq = 1, throttle = 1, roll = 0, pitch = 0, yaw = 0 } }
    client_end:send(1, protocol.input(0, inputs, 1, 1), false)
    host:poll()
    assert.are.equal(0, host:player_count())
    assert.is_true(server_end.closed)
  end)

  it('cleans up names before they reach the session', function()
    start_server()
    local c = connect('a\nn<script>' .. ('x'):rep(80))
    run({ c }, 6)
    local name = host.session.players[1].name
    assert.is_nil(name:find('[^%w _%-]'))
    assert.is_true(#name <= protocol.MAX_NAME_LENGTH)
  end)

  it('removes a player whose connection closes', function()
    start_server()
    local c = connect('ann')
    run({ c }, 6)
    c:close()
    host:poll()
    assert.are.equal(0, host:player_count())
    assert.are.equal(0, #host.session.world.entities)
  end)

  it('gives up when the server never answers', function()
    local _, client_end = loopback.pair()
    client_end:poll()
    local c = client.new({ transport = client_end, name = 'ann', vehicle = 'quad5', settings = game_settings })
    c:poll(game_settings.net.connect_timeout + 1)
    assert.are.equal('disconnected', c.status)
    assert.matches('no answer', c.reason, 1, true)
  end)

  it('treats a malformed server packet as a lost connection', function()
    start_server()
    local c, link = connect('ann')
    run({ c }, 6)
    link.server_end:send(1, '\5\0', true)
    c:poll(0)
    assert.are.equal('disconnected', c.status)
    assert.matches('bad data', c.reason, 1, true)
  end)
end)

describe('offline game', function()
  local offline = require 'src.net.offline'

  it('offers the same surface as the network client and flies', function()
    local game = offline.new({ mode = 'delivery', name = 'ann', vehicle = 'ten_inch', settings = settings.with() })
    assert.are.equal('joined', game.status)
    assert.are.equal(game.player, game.ctx.local_player)
    local vehicle = world.vehicle_of(game.world, game.player)
    assert.are.equal('ten_inch', vehicle.kind)

    game:poll(0)
    for _ = 1, 120 do game:tick(1, 0, 0, 0) end
    assert.is_true(vehicle.body.py > 1)
    local b = vehicle.body
    assert.are.same({ b.px, b.py, b.pz, b.qx, b.qy, b.qz, b.qw }, { game:pose(vehicle) })
    game:close()
  end)

  it('follows the session onto its new world after a restart', function()
    local game = offline.new({
      mode = 'delivery', name = 'ann', vehicle = 'quad5',
      settings = settings.with({ restart_delay = 0.05 }),
    })
    local first_world = game.world
    local limit = require('data.modes.delivery').time_limit * 120 + 60
    for _ = 1, limit do game:tick(0, 0, 0, 0) end
    assert.are_not.equal(first_world, game.world)
    assert.are.equal(game.session.world, game.world)
    assert.is_table(world.vehicle_of(game.world, game.player))
  end)
end)

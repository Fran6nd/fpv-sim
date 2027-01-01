-- Dedicated headless server: wires the authoritative server into LÖVR's main
-- loop. Runs with the graphics, audio and headset modules disabled.

local catalogue = require 'src.util.catalogue'
local config = require 'src.util.config'
local fixed_step = require 'src.util.fixed_step'
local lan = require 'src.net.lan'
local log = require 'src.util.log'
local modes = require 'src.modes'
local server = require 'src.net.server'
local session = require 'src.sim.session'
local transport = require 'src.net.transport'
local version = require 'src.util.version'

local dedicated = {}

local SETTINGS_SCHEMA = {
  tick_rate = 'number',
  max_catchup_steps = 'number',
  default_mode = 'string',
  max_players = 'number',
  net = {
    port = 'number',
    discovery = { port = 'number', probe_interval = 'number', expiry = 'number' },
  },
}

local DEFAULT_NAME = 'FPV Sim server'

-- Longest single sleep, so the loop stays responsive to network traffic.
local MAX_SLEEP = 0.002

-- options: parsed command line (see util/args.lua).
function dedicated.install(options)
  local settings = config.load('data.game', SETTINGS_SCHEMA)
  local port = options.port or settings.net.port
  local mode = options.mode or settings.default_mode
  local release = version.current()
  local host, stepper, responder
  local ticks = 0

  -- What this server tells clients that look for servers on the local network.
  local announcement = {
    name = options.name or DEFAULT_NAME,
    port = port,
    mode = mode,
    map = options.map or catalogue.map_name(modes.config(mode)),
    version = release,
    players = 0,
    max_players = settings.max_players,
  }

  local function announce()
    announcement.players = host:player_count()
    return announcement
  end

  function lovr.load()
    host = server.new({
      session = session.new({ mode = mode, settings = settings, map = options.map }),
      transport = transport.listen(port, settings.max_players),
      settings = settings,
    })
    stepper = fixed_step.new(settings.tick_rate, settings.max_catchup_steps)
    log.info("server %s up: mode '%s' on %s, UDP port %d, %d Hz",
      release, mode, announcement.map, port, settings.tick_rate)

    local problem
    responder, problem = lan.responder(settings.net.discovery, announce)
    if responder then
      log.info("answering LAN discovery on UDP port %d as '%s'", settings.net.discovery.port, announcement.name)
    else
      log.warn('LAN discovery is off: %s', problem)
    end
  end

  function lovr.update(elapsed)
    host:poll()
    if responder then
      responder:poll()
    end
    for _ = 1, stepper:advance(elapsed) do
      host:tick()
      ticks = ticks + 1
      if options.ticks and ticks >= options.ticks then
        log.info('ran %d ticks, stopping', ticks)
        lovr.event.quit(0)
        return
      end
    end
    lovr.timer.sleep(math.min(stepper:time_to_next(), MAX_SLEEP))
  end

  function lovr.quit()
    if responder then
      responder:close()
    end
    if host then
      host:close()
      log.info('server stopped')
    end
    return false
  end
end

return dedicated

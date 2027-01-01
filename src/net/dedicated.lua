-- Dedicated headless server: wires the authoritative server into LÖVR's main
-- loop. Runs with the graphics, audio and headset modules disabled.

local config = require 'src.util.config'
local fixed_step = require 'src.util.fixed_step'
local log = require 'src.util.log'
local server = require 'src.net.server'
local session = require 'src.sim.session'
local transport = require 'src.net.transport'

local dedicated = {}

local SETTINGS_SCHEMA = {
  tick_rate = 'number',
  max_catchup_steps = 'number',
  default_mode = 'string',
  max_players = 'number',
  net = { port = 'number' },
}

-- Longest single sleep, so the loop stays responsive to network traffic.
local MAX_SLEEP = 0.002

-- options: parsed command line (see util/args.lua).
function dedicated.install(options)
  local settings = config.load('data.game', SETTINGS_SCHEMA)
  local port = options.port or settings.net.port
  local mode = options.mode or settings.default_mode
  local host, stepper
  local ticks = 0

  function lovr.load()
    host = server.new({
      session = session.new({ mode = mode, settings = settings }),
      transport = transport.listen(port, settings.max_players),
      settings = settings,
    })
    stepper = fixed_step.new(settings.tick_rate, settings.max_catchup_steps)
    log.info("server up: mode '%s', UDP port %d, %d Hz", mode, port, settings.tick_rate)
  end

  function lovr.update(elapsed)
    host:poll()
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
    if host then
      host:close()
      log.info('server stopped')
    end
    return false
  end
end

return dedicated

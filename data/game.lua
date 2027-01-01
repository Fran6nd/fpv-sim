-- Settings shared by the client and the server.

return {
  -- Simulation steps per second. The sim always advances in steps of 1/tick_rate.
  tick_rate = 120,
  -- Most sim steps run in one frame when catching up after a stall.
  max_catchup_steps = 8,

  default_mode = 'race',
  max_players = 16,
  -- Seconds the server shows a finished mode's result before starting it again.
  restart_delay = 10,

  world = {
    gravity = 9.81,         -- m/s^2
    air_density = 1.225,    -- kg/m^3, sea level at 15 C
    ground_height = 0,      -- m
    ground_friction = 6,    -- 1/s, horizontal velocity decay while touching ground
  },

  net = {
    port = 47420,
    -- A snapshot goes to every client once per this many sim ticks.
    snapshot_every = 2,
    -- Snapshots kept as delta baselines, on both ends.
    snapshot_history = 64,
    -- Each input packet repeats this many recent inputs to survive packet loss.
    input_redundancy = 4,
    -- Inputs the server buffers per client before it skips ahead to catch up.
    input_buffer = 12,
    -- Seconds a client waits for the server to answer before giving up.
    connect_timeout = 5,

    -- LAN discovery (net/discovery.lua): servers listen for probes here.
    discovery = {
      port = 47421,
      -- Seconds between the probes a client broadcasts while it looks.
      probe_interval = 1,
      -- Seconds without an answer after which a client forgets a server.
      expiry = 3.5,
    },
  },
}

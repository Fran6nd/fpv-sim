-- The `ctx` handed to game modes: their only view of the simulation.
--
-- Fields
--   ctx.world          sim world (use the src.sim.world query functions on it)
--   ctx.world.terrain  voxel terrain of the mode's map (use the src.sim.terrain
--                      queries on it: solid, height, raycast), or nil when the
--                      mode's data names no `map`
--   ctx.config         the mode's data table (data/modes/<id>.lua)
--   ctx.state          mode state; replicated from server to clients, so keep it
--                      to numbers, strings, booleans and tables of those
--   ctx.scratch        mode-private working data; never replicated
--   ctx.authoritative  true where the mode decides outcomes (server, offline)
--   ctx.dt             fixed simulation step in seconds
--   ctx.tick_rate      simulation steps per second
--   ctx.local_player   client only: id of the player at this machine
--   ctx.hud            client only: HUD sink with hud:line(text)
-- Helpers
--   ctx.players()                            players sorted by id: { id, name }
--   ctx.vehicle(player_id)                   entity the player flies, or nil
--   ctx.entity(id)                           entity by id, or nil
--   ctx.ground_height(x, z)                  height of the surface under a point:
--                                            terrain top or the flat ground
--   ctx.spawn(kind, x, y, z, yaw, owner)     authoritative only
--   ctx.despawn(id)                          authoritative only
--   ctx.place(entity, x, y, z, yaw)          authoritative only; teleport
--   ctx.set_payload(entity, mass)            authoritative only; carried mass, kg

local world = require 'src.sim.world'

local context = {}

local function authoritative_only(ctx, action)
  if not ctx.authoritative then
    error(("ctx.%s is only available where the mode is authoritative"):format(action), 3)
  end
end

-- options: world, config, authoritative, tick_rate, players (function returning
-- the sorted player array).
function context.new(options)
  local ctx = {
    world = options.world,
    config = options.config,
    state = {},
    scratch = {},
    authoritative = options.authoritative,
    tick_rate = options.tick_rate,
    dt = 1 / options.tick_rate,
    players = options.players,
  }

  function ctx.vehicle(player_id)
    return world.vehicle_of(ctx.world, player_id)
  end

  function ctx.entity(id)
    return world.get(ctx.world, id)
  end

  function ctx.ground_height(x, z)
    return world.ground_height(ctx.world, x, z)
  end

  function ctx.spawn(kind, x, y, z, yaw, owner)
    authoritative_only(ctx, 'spawn')
    return world.spawn(ctx.world, kind, x, y, z, yaw, owner or 0)
  end

  function ctx.despawn(id)
    authoritative_only(ctx, 'despawn')
    world.despawn(ctx.world, id)
  end

  function ctx.place(entity, x, y, z, yaw)
    authoritative_only(ctx, 'place')
    world.place(entity, x, y, z, yaw)
  end

  function ctx.set_payload(entity, mass)
    authoritative_only(ctx, 'set_payload')
    entity.payload = mass
  end

  return ctx
end

return context

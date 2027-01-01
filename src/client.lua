-- Client application: wires input, the frontend, the game (offline session or
-- network client) and the renderer into LÖVR's callbacks.
--
-- The app starts in the frontend (ui/frontend.lua): splash screen, then the
-- menus a flight is started from. Escape in a flight returns to them. Naming
-- a flight on the command line (--connect, --mode, --map or --ticks) skips
-- the frontend and starts that flight at once.
--
-- Output paths
--   screen    the FPV view is rendered into the video target (render/video.lua)
--             and shown in the window; the same image feeds a goggles link
--   headset   with --vr the view is drawn straight into the headset's eyes,
--             with the head pose replaced by the FPV camera

local address = require 'src.net.address'
local camera = require 'src.render.camera'
local catalogue = require 'src.util.catalogue'
local config = require 'src.util.config'
local controls = require 'src.input.controls'
local fixed_step = require 'src.util.fixed_step'
local frontend = require 'src.ui.frontend'
local goggles_link = require 'src.bridge.goggles_link'
local goggles_settings = require 'src.util.goggles_settings'
local http_fetch = require 'src.net.http_fetch'
local hud = require 'src.render.hud'
local lan = require 'src.net.lan'
local log = require 'src.util.log'
local menu_view = require 'src.render.menu'
local net_client = require 'src.net.client'
local offline = require 'src.net.offline'
local options = require 'src.util.options'
local quat = require 'src.util.quat'
local scene = require 'src.render.scene'
local setup_menu = require 'src.util.setup_menu'
local transport = require 'src.net.transport'
local version = require 'src.util.version'
local video = require 'src.render.video'
local world = require 'src.sim.world'

local client = {}

local SETTINGS_SCHEMA = {
  tick_rate = 'number',
  max_catchup_steps = 'number',
  default_mode = 'string',
  world = 'table',
  net = {
    port = 'number',
    discovery = { port = 'number', probe_interval = 'number', expiry = 'number' },
  },
}

local SERVERS_SCHEMA = { list_url = 'string', refresh_interval = 'number' }

local CAMERA_MOUNT_SCHEMA = { forward = 'number', up = 'number' }

local APP = { name = 'FPV SIM', tagline = 'Race, deliver and fly free. Solo or online.' }
local KINDS_DIRECTORY = 'data/kinds'
local MODES_DIRECTORY = 'data/modes'
local MAPS_DIRECTORY = 'assets/maps'
local OPTIONS_FILE = 'options.txt'
local GOGGLES_SETTINGS_FILE = 'goggles.txt'
local DEFAULT_NAME = 'pilot'
local SKY = { 0.53, 0.72, 0.9 }
local METRES_PER_SECOND_TO_KMH = 3.6

-- Where the view sits while the local player has no vehicle.
local SPECTATOR = { x = 0, y = 4, z = 14 }

local function server_address(cli, settings)
  local host, port = address.parse(cli.connect, cli.port or settings.net.port)
  if not host then
    error(('--connect: %s'):format(port), 0)
  end
  return address.format(host, port)
end

-- The goggles link settings, saved beside the options in the save directory and
-- independent of them. Defaults come from data/input/goggles.lua; a missing,
-- partial or corrupt file falls back to those without failing startup.
local function load_goggles_settings()
  local store = goggles_settings.new(config.load('data.input.goggles'))
  local saved = lovr.filesystem.read(GOGGLES_SETTINGS_FILE)
  if saved then
    for _, problem in ipairs(store:decode(saved)) do
      log.warn('saved goggles settings: %s', problem)
    end
  end
  return store
end

local function save_goggles_settings(store)
  local ok, problem = lovr.filesystem.write(GOGGLES_SETTINGS_FILE, store:encode())
  if not ok then
    log.error('cannot save goggles settings: %s', tostring(problem))
  end
end

-- The goggles link as the frontend's Goggles screen works it (ui/frontend.lua),
-- or nil when there is no link. `store` holds the pilot-editable settings;
-- `persist` saves them; a valid change is applied to the live link at once.
local function goggles_controls(goggles, store, persist)
  if not goggles then
    return nil
  end
  return {
    configured = function() return goggles:is_configured() end,
    status = function() return goggles:status() end,
    detect = function() return goggles:detect() end,
    install_recorder = function() return goggles:install_recorder() end,
    start = function() return goggles:start_stream() end,
    stop = function() goggles:stop_stream() end,
    settings = function() return store:snapshot() end,
    apply = function(key, text)
      local ok, problem = store:set(key, text)
      if not ok then
        return false, problem
      end
      persist()
      goggles:reconfigure(store:link_settings())
      return true
    end,
  }
end

-- goggles: the goggles link, or nil when the view goes to a headset.
-- goggles_store: the pilot-editable link settings (nil with the link).
local function new_frontend(cli, settings, pilot_options, goggles, goggles_store, with_splash)
  local servers = config.load('data.servers', SERVERS_SCHEMA)
  local files = lovr.filesystem.getDirectoryItems
  return frontend.new({
    app = APP,
    version = version.current(),
    options = pilot_options,
    drones = catalogue.drones(files(KINDS_DIRECTORY), pilot_options, settings.world),
    modes = catalogue.modes(files(MODES_DIRECTORY), pilot_options),
    maps = catalogue.maps(files(MAPS_DIRECTORY), MAPS_DIRECTORY, pilot_options, config.load('data.maps')),
    default_port = cli.port or settings.net.port,
    list = { url = servers.list_url, refresh_interval = servers.refresh_interval },
    fetch = http_fetch.start,
    scan = function() return lan.scanner(settings.net.discovery) end,
    goggles = goggles_controls(goggles, goggles_store, function() save_goggles_settings(goggles_store) end),
    splash = with_splash,
  })
end

local function load_options()
  local pilot_options = options.new(config.load('data.options'))
  local saved = lovr.filesystem.read(OPTIONS_FILE)
  if saved then
    for _, problem in ipairs(pilot_options:decode(saved)) do
      log.warn('saved options: %s', problem)
    end
  end
  return pilot_options
end

local function save_options(pilot_options)
  local ok, problem = lovr.filesystem.write(OPTIONS_FILE, pilot_options:encode())
  if not ok then
    log.error('cannot save options: %s', tostring(problem))
  end
end

-- options: parsed command line (see util/args.lua).
function client.install(cli)
  if cli.capture and (cli.vr or not cli.ticks) then
    error('--capture needs --ticks and cannot be combined with --vr', 0)
  end

  local settings = config.load('data.game', SETTINGS_SCHEMA)
  -- A flight named on the command line: no frontend first, and the process
  -- ends with an error if the flight cannot be joined.
  local direct = cli.connect ~= nil or cli.mode ~= nil or cli.map ~= nil or cli.ticks ~= nil
  local name = cli.name or DEFAULT_NAME
  -- game is nil while the frontend is showing.
  local game, joining, front, pilot, stepper, display, target, pilot_options, menu
  -- The link to FPV goggles, fed from the video target; nil with --vr. Its
  -- pilot-editable settings live in goggles_store (the Settings screen edits it).
  local goggles, goggles_store
  local camera_mounts = {}
  local ticks, frames = 0, 0

  local function camera_mount(w, kind_name)
    local mount = camera_mounts[kind_name]
    if not mount then
      local source = 'data.kinds.' .. kind_name
      mount = config.validate(source, world.kind(w, kind_name).def, { camera = CAMERA_MOUNT_SCHEMA }).camera
      camera_mounts[kind_name] = mount
    end
    return mount
  end

  local function make_target()
    local format = pilot_options:choice('video_format')
    return video.new(format.width, format.height)
  end

  -- Camera pose for this frame plus the vehicle it rides on (nil when spectating).
  local function view_pose()
    local vehicle = game and game.status == 'joined' and world.vehicle_of(game.world, game.player)
    if not vehicle then
      return nil, SPECTATOR.x, SPECTATOR.y, SPECTATOR.z, 0, 0, 0, 1
    end
    local tilt = math.rad(pilot_options:choice('tilt').degrees)
    local px, py, pz, qx, qy, qz, qw = game:pose(vehicle)
    return vehicle, camera.pose(px, py, pz, qx, qy, qz, qw, camera_mount(game.world, vehicle.kind), tilt)
  end

  local function add_telemetry(vehicle)
    local b = vehicle.body
    local speed = math.sqrt(b.vx * b.vx + b.vy * b.vy + b.vz * b.vz)
    display:foot(('%3.0f km/h   %4.1f m   throttle %3.0f%%'):format(
      speed * METRES_PER_SECOND_TO_KMH, b.py - game.world.ground_height, pilot.throttle * 100))
  end

  -- Draws world and overlay into a pass whose view is already set up.
  local function draw_frame(pass, vehicle, x, y, z, qx, qy, qz, qw, half_width, half_height)
    local angle, ax, ay, az = quat.to_angle_axis(qx, qy, qz, qw)
    if not game then
      menu_view.draw(pass, front:view(), x, y, z, angle, ax, ay, az, half_width, half_height)
      return
    end
    if game.status == 'joined' then
      scene.draw(pass, game, vehicle)
      local meshed = scene.terrain_progress()
      if meshed then
        display:line(('Building terrain %d%%'):format(meshed * 100))
      end
      game.ctx.hud = display
      if game.mode.draw then
        game.mode.draw(game.ctx, pass)
      end
      if vehicle then
        add_telemetry(vehicle)
      end
    else
      display:line(('Connecting to %s...'):format(joining))
      display:line('')
      display:line('esc cancel')
    end

    if menu.open then
      display:clear()
      menu:each_line(function(text) display:line(text) end)
    elseif not pilot_options:choice('osd').enabled then
      display:clear()
    end
    display:draw(pass, x, y, z, angle, ax, ay, az, half_width, half_height)
  end

  local function draw_to_screen(window)
    local vehicle, x, y, z, qx, qy, qz, qw = view_pose()
    local fov = math.rad(pilot_options:choice('fov').degrees)
    local horizontal, vertical = camera.half_angles(fov, target.aspect)
    local angle, ax, ay, az = quat.to_angle_axis(qx, qy, qz, qw)
    local pass = target:begin(x, y, z, angle, ax, ay, az, fov)
    draw_frame(pass, vehicle, x, y, z, qx, qy, qz, qw, math.tan(horizontal), math.tan(vertical))
    target:present(window)
    local submitted = lovr.graphics.submit(pass, window)
    -- A capture reads the target back; the empty submit starts it this frame.
    if goggles and goggles:capture(target:texture(), lovr.timer.getTime()) then
      lovr.graphics.submit()
    end
    return submitted
  end

  local function draw_to_headset(pass)
    local vehicle, x, y, z, qx, qy, qz, qw = view_pose()
    local hx, hy, hz, head_angle, hax, hay, haz = lovr.headset.getPose('head')
    local hqx, hqy, hqz, hqw = quat.from_axis_angle(head_angle, hax, hay, haz)
    for eye = 1, lovr.headset.getViewCount() do
      local ex, ey, ez, eye_angle, eax, eay, eaz = lovr.headset.getViewPose(eye)
      local eqx, eqy, eqz, eqw = quat.from_axis_angle(eye_angle, eax, eay, eaz)
      local rx, ry, rz, rqx, rqy, rqz, rqw = camera.relative(
        hx, hy, hz, hqx, hqy, hqz, hqw, ex, ey, ez, eqx, eqy, eqz, eqw)
      local vx, vy, vz, vqx, vqy, vqz, vqw = camera.compose(
        x, y, z, qx, qy, qz, qw, rx, ry, rz, rqx, rqy, rqz, rqw)
      pass:setViewPose(eye, vx, vy, vz, quat.to_angle_axis(vqx, vqy, vqz, vqw))
    end
    local left, right, up, down = lovr.headset.getViewAngles(1)
    draw_frame(pass, vehicle, x, y, z, qx, qy, qz, qw,
      math.tan(math.min(left, right)), math.tan(math.min(up, down)))
  end

  -- map: name of the map to fly instead of the mode's own, or nil.
  local function start_solo(mode, vehicle, map)
    log.info("solo flight: mode '%s', vehicle '%s', map '%s'", mode, vehicle, map or "the mode's own")
    game = offline.new({ mode = mode, name = name, vehicle = vehicle, settings = settings, map = map })
    stepper = nil
  end

  -- label: what the server is called while the connection is being made.
  -- Returns true, or false and why no connection could even be attempted.
  local function start_join(server, label)
    log.info('connecting to %s', server)
    local opened, link = pcall(transport.connect, server)
    if not opened then
      return false, tostring(link)
    end
    game = net_client.new({
      transport = link,
      name = name,
      vehicle = pilot_options:choice('vehicle').kind,
      settings = settings,
    })
    joining = label
    stepper = nil
    return true
  end

  local function leave_game()
    game:close()
    game = nil
    scene.release_terrain()
    menu.open = false
  end

  -- Rebuilds the video target for a new video format. The goggles stream
  -- carries one frame size, so a running one is restarted around the change.
  local function remake_target()
    if not target then
      return
    end
    local streaming = goggles:is_streaming()
    goggles:stop_stream()
    target:release()
    target = make_target()
    if streaming and not goggles:start_stream() then
      log.error('goggles stream not restarted at the new video format: %s', goggles.message)
    end
  end

  local REQUESTS = {
    solo = function(request)
      front:suspend()
      start_solo(request.mode, request.vehicle, request.map)
    end,
    join = function(request)
      front:suspend()
      local started, problem = start_join(request.address, request.name)
      if not started then
        log.error('cannot connect to %s: %s', request.address, problem)
        front:notify('error', ('Cannot connect to %s: %s'):format(request.name, problem))
      end
    end,
    option_changed = function(request)
      if request.key == 'video_format' then
        remake_target()
      end
    end,
    save_options = function()
      save_options(pilot_options)
    end,
    quit = function()
      lovr.event.quit(0)
    end,
  }

  local function update_frontend(elapsed)
    front:update(elapsed)
    local request = front:take_request()
    while request do
      REQUESTS[request.type](request)
      request = front:take_request()
    end
  end

  -- The game ended on its own: the server refused or dropped the connection.
  local function game_lost()
    local reason = tostring(game.reason)
    log.error('left the game: %s', reason)
    if direct then
      lovr.event.quit(1)
      return
    end
    leave_game()
    front:notify('error', ('Left %s: %s'):format(joining, reason))
  end

  function lovr.load()
    lovr.graphics.setBackgroundColor(SKY[1], SKY[2], SKY[3])
    pilot_options = load_options()
    menu = setup_menu.new(pilot_options)
    display = hud.new()
    pilot = controls.new()
    if not cli.vr then
      target = make_target()
      goggles_store = load_goggles_settings()
      goggles = goggles_link.new(goggles_store:link_settings(), function()
        return target.width, target.height
      end)
    end
    front = new_frontend(cli, settings, pilot_options, goggles, goggles_store, not direct)

    if cli.connect then
      local server = server_address(cli, settings)
      local started, problem = start_join(server, server)
      if not started then
        error(('cannot connect to %s: %s'):format(server, problem), 0)
      end
    elseif direct then
      start_solo(cli.mode or settings.default_mode, pilot_options:choice('vehicle').kind, cli.map)
    end
  end

  function lovr.update(elapsed)
    if goggles then
      goggles:poll()
    end
    if not game then
      update_frontend(elapsed)
      return
    end
    game:poll(elapsed)
    if game.status == 'rejected' or game.status == 'disconnected' then
      game_lost()
      return
    end
    if game.status ~= 'joined' then
      return
    end
    local simple = pilot_options:choice('keyboard').simple
    local vehicle = world.vehicle_of(game.world, game.player)

    if not stepper then
      stepper = fixed_step.new(game.ctx.tick_rate, settings.max_catchup_steps)
    end
    local dt = 1 / game.ctx.tick_rate
    for _ = 1, stepper:advance(elapsed) do
      pilot:update(dt, not menu.open, simple, vehicle, game.world.gravity)
      game:tick(pilot.throttle, pilot.roll, pilot.pitch, pilot.yaw)
      ticks = ticks + 1
    end

    if cli.ticks and ticks >= cli.ticks and frames > 0 then
      if cli.capture then
        log.info('frame saved to %s', target:save(cli.capture))
      end
      log.info('ran %d ticks, stopping', ticks)
      lovr.event.quit(0)
    end
  end

  function lovr.draw(pass)
    frames = frames + 1
    if cli.vr then
      return draw_to_headset(pass)
    end
    return draw_to_screen(pass)
  end

  function lovr.keypressed(key)
    if not game then
      front:key(key)
    elseif key == 'escape' then
      leave_game()
    elseif key == 'tab' then
      if menu:toggle() then
        save_options(pilot_options)
      end
    elseif menu:key(key) == 'video_format' then
      remake_target()
    end
  end

  function lovr.textinput(text)
    if not game then
      front:text(text)
    end
  end

  function lovr.quit()
    if game then
      game:close()
    end
    scene.release_terrain()
    if front then
      front:suspend()
    end
    if goggles then
      goggles:close()
    end
    return false
  end
end

return client

-- Client application: wires input, the game (offline session or network
-- client) and the renderer into LÖVR's callbacks.
--
-- Output paths
--   screen    the FPV view is rendered into the video target (render/video.lua)
--             and shown in the window; the same image feeds a goggles link
--   headset   with --vr the view is drawn straight into the headset's eyes,
--             with the head pose replaced by the FPV camera

local camera = require 'src.render.camera'
local config = require 'src.util.config'
local controls = require 'src.input.controls'
local fixed_step = require 'src.util.fixed_step'
local hud = require 'src.render.hud'
local log = require 'src.util.log'
local net_client = require 'src.net.client'
local offline = require 'src.net.offline'
local options = require 'src.util.options'
local quat = require 'src.util.quat'
local scene = require 'src.render.scene'
local setup_menu = require 'src.util.setup_menu'
local transport = require 'src.net.transport'
local video = require 'src.render.video'
local world = require 'src.sim.world'

local client = {}

local SETTINGS_SCHEMA = {
  tick_rate = 'number',
  max_catchup_steps = 'number',
  default_mode = 'string',
  net = { port = 'number' },
}

local CAMERA_MOUNT_SCHEMA = { forward = 'number', up = 'number' }

local OPTIONS_FILE = 'options.txt'
local DEFAULT_NAME = 'pilot'
local SKY = { 0.53, 0.72, 0.9 }
local METRES_PER_SECOND_TO_KMH = 3.6

-- Where the view sits while the local player has no vehicle.
local SPECTATOR = { x = 0, y = 4, z = 14 }

local function server_address(cli, settings)
  if cli.connect:find(':', 1, true) then
    return cli.connect
  end
  return ('%s:%d'):format(cli.connect, cli.port or settings.net.port)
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
  local game, pilot, stepper, display, target, pilot_options, menu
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
    local vehicle = game.status == 'joined' and world.vehicle_of(game.world, game.player)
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
    if game.status == 'joined' then
      scene.draw(pass, game, vehicle)
      game.ctx.hud = display
      if game.mode.draw then
        game.mode.draw(game.ctx, pass)
      end
      if vehicle then
        add_telemetry(vehicle)
      end
    else
      display:line('Connecting...')
    end

    if menu.open then
      display:clear()
      menu:each_line(function(text) display:line(text) end)
    elseif not pilot_options:choice('osd').enabled then
      display:clear()
    end
    local angle, ax, ay, az = quat.to_angle_axis(qx, qy, qz, qw)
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
    return lovr.graphics.submit(pass, window)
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

  function lovr.load()
    lovr.graphics.setBackgroundColor(SKY[1], SKY[2], SKY[3])
    pilot_options = load_options()
    menu = setup_menu.new(pilot_options)
    display = hud.new()
    pilot = controls.new()
    if not cli.vr then
      target = make_target()
    end

    local name = cli.name or DEFAULT_NAME
    local vehicle = pilot_options:choice('vehicle').kind
    if cli.connect then
      local address = server_address(cli, settings)
      log.info('connecting to %s', address)
      game = net_client.new({ transport = transport.connect(address), name = name, vehicle = vehicle, settings = settings })
    else
      game = offline.new({
        mode = cli.mode or settings.default_mode, name = name, vehicle = vehicle, settings = settings,
      })
    end
  end

  function lovr.update(elapsed)
    game:poll(elapsed)
    if game.status == 'rejected' or game.status == 'disconnected' then
      log.error('left the game: %s', tostring(game.reason))
      lovr.event.quit(1)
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
    if key == 'escape' then
      lovr.event.quit(0)
    elseif key == 'tab' then
      if menu:toggle() then
        save_options(pilot_options)
      end
    elseif menu:key(key) == 'video_format' and target then
      target:release()
      target = make_target()
    end
  end

  function lovr.quit()
    if game then
      game:close()
    end
    return false
  end
end

return client

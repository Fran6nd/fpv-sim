-- The frontend: everything a player sees before a flight. A stack of screens
-- (splash, main menu, drone, level and map pickers, options, multiplayer,
-- server list, LAN games, direct connect) driven by keys and time.
--
-- Logic only. Each frame the app asks for view(), a plain description of the
-- current screen that render/menu.lua draws, and for take_request(), what the
-- player asked the app to do:
--
--   { type = 'solo', mode = id, vehicle = kind, map = name }
--                                                   start an offline flight;
--                                                   map is nil for the mode's own
--   { type = 'join', address = 'host:port', name = label }   join a server
--   { type = 'option_changed', key = option key }   an option took a new value
--   { type = 'save_options' }                       picks changed; persist them
--   { type = 'quit' }
--
-- The network is reached only through two functions the app passes in, so all
-- of this runs in the unit tests:
--
--   fetch(url) -> download    download:poll() -> nil | { body } | { problem }
--   scan()     -> scanner     or nil and the reason LAN discovery is
--                             unavailable; see net/discovery.lua

local address = require 'src.net.address'
local server_list = require 'src.net.server_list'
local setup_menu = require 'src.util.setup_menu'

local frontend = {}

local SPLASH_FADE_IN = 0.6
local SPLASH_HOLD = 2.2
local SPLASH_FADE_OUT = 0.5
local SPLASH_DURATION = SPLASH_FADE_IN + SPLASH_HOLD + SPLASH_FADE_OUT

-- Rows of a list shown at once; longer lists scroll with the cursor.
local VISIBLE_ROWS = 9
local MAX_ADDRESS_LENGTH = 64
local MAX_NAME_SHOWN = 28
local METRES_PER_SECOND_TO_KMH = 3.6

local SELECT_KEYS = { ['return'] = true, kpenter = true, space = true }
local BACK_KEYS = { escape = true, backspace = true }

local FOOTER_LIST = 'up/down select    enter choose    esc back'
local FOOTER_LEVEL = 'up/down select    enter choose, then pick the map    esc back'

local Frontend = {}
Frontend.__index = Frontend

local SCREENS = {}

---------------------------------------------------------------------------------
-- Shared helpers
---------------------------------------------------------------------------------

local function request(self, entry)
  self.requests[#self.requests + 1] = entry
end

local function open(self, id)
  local screen = SCREENS[id]
  self.stack[#self.stack + 1] = id
  self.cursor[id] = self.cursor[id] or 1
  if screen.enter then
    screen.enter(self)
  end
end

local function close(self)
  local screen = SCREENS[self.stack[#self.stack]]
  if screen.leave then
    screen.leave(self)
  end
  self.stack[#self.stack] = nil
  self.notice = nil
end

local function move_cursor(self, id, key, count)
  if count == 0 then
    return
  end
  local cursor = math.min(self.cursor[id], count)
  if key == 'up' then
    cursor = (cursor - 2) % count + 1
  elseif key == 'down' then
    cursor = cursor % count + 1
  end
  self.cursor[id] = cursor
end

local function shorten(text, limit)
  if #text <= limit then
    return text
  end
  return text:sub(1, limit - 3) .. '...'
end

local function drone_by_kind(self, kind)
  for index, drone in ipairs(self.drones) do
    if drone.kind == kind then
      return drone, index
    end
  end
  return nil
end

local function mode_by_id(self, id)
  for index, mode in ipairs(self.modes) do
    if mode.id == id then
      return mode, index
    end
  end
  return nil
end

local function chosen_drone(self)
  return drone_by_kind(self, self.options:choice('vehicle').kind)
end

local function chosen_mode(self)
  return mode_by_id(self, self.options:choice('mode').mode)
end

-- The map the pilot picked over the mode's own (an entry of the catalogue and
-- its position there), or nil when the mode flies its own.
local function chosen_map(self)
  local name = self.options:choice('map').map
  for index, map in ipairs(self.maps) do
    if map.name == name then
      return map, index
    end
  end
  return nil
end

-- What the ground of the next solo flight is called.
local function chosen_map_label(self)
  local map = chosen_map(self)
  return map and map.label or chosen_mode(self).map
end

-- The common shape of every list screen's view.
local function list_view(self, id, title, rows, footer)
  local cursor = math.min(self.cursor[id], math.max(#rows, 1))
  local first = math.max(1, math.min(cursor - math.floor(VISIBLE_ROWS / 2), #rows - VISIBLE_ROWS + 1))
  return {
    kind = 'list',
    id = id,
    title = title,
    rows = rows,
    cursor = cursor,
    first = first,
    last = math.min(#rows, first + VISIBLE_ROWS - 1),
    footer = footer or FOOTER_LIST,
    notice = self.notice,
    version = self.version,
    time = self.time,
  }
end

local function server_detail(server)
  return ('%s on %s    %d/%d'):format(server.mode, server.map, server.players, server.max_players)
end

-- A row for a server, flagged when its release differs from this client's.
local function server_row(self, server, place)
  local rating = server_list.compatibility(server.version, self.version)
  local row = {
    label = shorten(server.name, MAX_NAME_SHOWN),
    detail = ('%s    %s    %s'):format(server_detail(server), place, server.version),
  }
  if rating ~= 'compatible' then
    row.tone = 'warn'
    row.detail = ('%s  (%s build)'):format(row.detail, rating)
  elseif server.players >= server.max_players then
    row.tone = 'dim'
    row.detail = row.detail .. '  (full)'
  end
  return row
end

local function join(self, server)
  request(self, { type = 'join', address = server.address, name = server.name })
end

---------------------------------------------------------------------------------
-- Splash
---------------------------------------------------------------------------------

local function leave_splash(self)
  self.stack = {}
  open(self, 'main')
end

SCREENS.splash = {
  update = function(self, elapsed)
    self.splash_time = self.splash_time + elapsed
    if self.splash_time >= SPLASH_DURATION then
      leave_splash(self)
    end
  end,

  key = function(self)
    leave_splash(self)
  end,

  view = function(self)
    local t = self.splash_time
    local fade = 1
    if t < SPLASH_FADE_IN then
      fade = t / SPLASH_FADE_IN
    elseif t > SPLASH_FADE_IN + SPLASH_HOLD then
      fade = math.max(0, (SPLASH_DURATION - t) / SPLASH_FADE_OUT)
    end
    return {
      kind = 'splash',
      id = 'splash',
      name = self.app.name,
      tagline = self.app.tagline,
      version = self.version,
      fade = fade,
      time = self.time,
    }
  end,
}

---------------------------------------------------------------------------------
-- Main menu
---------------------------------------------------------------------------------

local MAIN_ITEMS = { 'solo', 'multiplayer', 'drone', 'level', 'options', 'quit' }

local MAIN_ACTIONS = {
  solo = function(self)
    local map = chosen_map(self)
    request(self, {
      type = 'solo',
      mode = chosen_mode(self).id,
      vehicle = chosen_drone(self).kind,
      map = map and map.name,
    })
  end,
  multiplayer = function(self) open(self, 'multiplayer') end,
  drone = function(self) open(self, 'drone') end,
  level = function(self) open(self, 'level') end,
  options = function(self) open(self, 'options') end,
  quit = function(self) request(self, { type = 'quit' }) end,
}

SCREENS.main = {
  key = function(self, key)
    if key == 'escape' then
      request(self, { type = 'quit' })
    elseif SELECT_KEYS[key] then
      MAIN_ACTIONS[MAIN_ITEMS[self.cursor.main]](self)
    else
      move_cursor(self, 'main', key, #MAIN_ITEMS)
    end
  end,

  view = function(self)
    local drone, mode = chosen_drone(self), chosen_mode(self)
    local view = list_view(self, 'main', self.app.name, {
      { label = 'Solo', detail = ('%s on %s, %s'):format(mode.label, chosen_map_label(self), drone.label) },
      { label = 'Multiplayer', detail = 'server list, LAN games, direct connect' },
      { label = 'Drone', detail = drone.label },
      { label = 'Level', detail = ('%s on %s'):format(mode.label, chosen_map_label(self)) },
      { label = 'Options', detail = '' },
      { label = 'Quit', detail = '' },
    }, 'up/down select    enter choose    esc quit')
    view.logo = true
    return view
  end,
}

---------------------------------------------------------------------------------
-- Drone picker
---------------------------------------------------------------------------------

SCREENS.drone = {
  enter = function(self)
    local _, index = chosen_drone(self)
    self.cursor.drone = index
  end,

  key = function(self, key)
    if BACK_KEYS[key] then
      close(self)
    elseif SELECT_KEYS[key] then
      self.options:set('vehicle', self.drones[self.cursor.drone].choice)
      request(self, { type = 'save_options' })
      close(self)
    else
      move_cursor(self, 'drone', key, #self.drones)
    end
  end,

  view = function(self)
    local current = chosen_drone(self)
    local rows = {}
    for index, drone in ipairs(self.drones) do
      rows[index] = {
        label = drone.label,
        detail = ('%3.0f km/h    climb %2.0f m/s    hover at %2.0f%% throttle    %4.0f g'):format(
          drone.top_speed * METRES_PER_SECOND_TO_KMH, drone.climb_rate, drone.hover * 100, drone.mass * 1000),
        marked = drone == current,
      }
    end
    local view = list_view(self, 'drone', 'DRONE', rows)
    view.status = { tone = 'dim', text = 'Top speed, climb and hover are measured from the flight model.' }
    return view
  end,
}

---------------------------------------------------------------------------------
-- Level picker: the mode, then the map to fly it on
---------------------------------------------------------------------------------

SCREENS.level = {
  enter = function(self)
    local _, index = chosen_mode(self)
    self.cursor.level = index
  end,

  key = function(self, key)
    if BACK_KEYS[key] then
      close(self)
    elseif SELECT_KEYS[key] then
      self.options:set('mode', self.modes[self.cursor.level].choice)
      request(self, { type = 'save_options' })
      open(self, 'map')
    else
      move_cursor(self, 'level', key, #self.modes)
    end
  end,

  view = function(self)
    local current = chosen_mode(self)
    local rows = {}
    for index, mode in ipairs(self.modes) do
      rows[index] = {
        label = mode.label,
        detail = ('own map: %s    drones allowed: %d'):format(mode.map, mode.vehicles),
        marked = mode == current,
      }
    end
    local view = list_view(self, 'level', 'LEVEL', rows, FOOTER_LEVEL)
    view.status = { tone = 'dim', text = ('Flying on: %s'):format(chosen_map_label(self)) }
    return view
  end,
}

-- Row 1 keeps the mode's own map; the installed maps follow.
local OWN_MAP_ROW = 1
local OWN_MAP_CHOICE = 'mode'

SCREENS.map = {
  enter = function(self)
    local _, index = chosen_map(self)
    self.cursor.map = index and index + OWN_MAP_ROW or OWN_MAP_ROW
  end,

  key = function(self, key)
    if BACK_KEYS[key] then
      close(self)
    elseif SELECT_KEYS[key] then
      local picked = self.maps[self.cursor.map - OWN_MAP_ROW]
      self.options:set('map', picked and picked.choice or OWN_MAP_CHOICE)
      request(self, { type = 'save_options' })
      close(self)
      close(self)
    else
      move_cursor(self, 'map', key, #self.maps + OWN_MAP_ROW)
    end
  end,

  view = function(self)
    local mode, current = chosen_mode(self), chosen_map(self)
    local rows = {
      { label = "The mode's own", detail = mode.map, marked = current == nil },
    }
    for index, map in ipairs(self.maps) do
      rows[index + OWN_MAP_ROW] = { label = map.label, detail = map.file, marked = map == current }
    end
    local view = list_view(self, 'map', ('MAP FOR %s'):format(mode.label:upper()), rows)
    if #self.maps == 0 then
      view.status = { tone = 'dim', text = 'No voxel maps are installed.' }
    else
      view.status = { tone = 'dim', text = "A picked map replaces the mode's own for solo flights." }
    end
    return view
  end,
}

---------------------------------------------------------------------------------
-- Options: the setup screen's cursor and keys (util/setup_menu.lua)
---------------------------------------------------------------------------------

SCREENS.options = {
  enter = function(self)
    self.setup.open = true
  end,

  leave = function(self)
    self.setup.open = false
    request(self, { type = 'save_options' })
  end,

  key = function(self, key)
    if BACK_KEYS[key] or SELECT_KEYS[key] then
      close(self)
      return
    end
    local changed = self.setup:key(key)
    if changed then
      request(self, { type = 'option_changed', key = changed })
    end
  end,

  view = function(self)
    local rows = {}
    for index, definition in ipairs(self.options.definitions) do
      rows[index] = {
        label = definition.label,
        detail = ('<  %s  >'):format(self.options:choice(definition.key).label),
      }
    end
    self.cursor.options = self.setup.cursor
    return list_view(self, 'options', 'OPTIONS', rows, 'up/down select    left/right change    esc back')
  end,
}

---------------------------------------------------------------------------------
-- Multiplayer
---------------------------------------------------------------------------------

local MULTIPLAYER_ITEMS = { 'servers', 'lan', 'direct' }

SCREENS.multiplayer = {
  key = function(self, key)
    if BACK_KEYS[key] then
      close(self)
    elseif SELECT_KEYS[key] then
      open(self, MULTIPLAYER_ITEMS[self.cursor.multiplayer])
    else
      move_cursor(self, 'multiplayer', key, #MULTIPLAYER_ITEMS)
    end
  end,

  view = function(self)
    return list_view(self, 'multiplayer', 'MULTIPLAYER', {
      { label = 'Server list', detail = 'public servers' },
      { label = 'LAN games', detail = 'servers on your local network' },
      { label = 'Direct connect', detail = 'type a server address' },
    })
  end,
}

---------------------------------------------------------------------------------
-- Server list
---------------------------------------------------------------------------------

local function start_download(self)
  local browser = self.browser
  browser.download = self.fetch(self.list.url)
  browser.since_refresh = 0
end

local function finish_download(self, result)
  local browser = self.browser
  browser.download = nil
  if result.problem then
    browser.list = nil
    browser.problem = ('Cannot download the server list from %s: %s'):format(self.list.url, result.problem)
    return
  end
  local ok, list = pcall(server_list.parse, result.body)
  if not ok then
    browser.list = nil
    browser.problem = ('The server list at %s is unusable: %s'):format(self.list.url, tostring(list))
    return
  end
  browser.list = list
  browser.problem = nil
end

SCREENS.servers = {
  enter = function(self)
    if not self.browser.download then
      start_download(self)
    end
  end,

  update = function(self, elapsed)
    local browser = self.browser
    if browser.download then
      local result = browser.download:poll()
      if result then
        finish_download(self, result)
      end
      return
    end
    browser.since_refresh = browser.since_refresh + elapsed
    if browser.list and browser.since_refresh >= self.list.refresh_interval then
      start_download(self)
    end
  end,

  key = function(self, key)
    local browser = self.browser
    if BACK_KEYS[key] then
      close(self)
    elseif key == 'r' then
      if not browser.download then
        start_download(self)
      end
    elseif SELECT_KEYS[key] then
      if browser.problem and not browser.download then
        start_download(self)
      elseif browser.list and #browser.list.servers > 0 then
        join(self, browser.list.servers[math.min(self.cursor.servers, #browser.list.servers)])
      end
    elseif browser.list then
      move_cursor(self, 'servers', key, #browser.list.servers)
    end
  end,

  view = function(self)
    local browser = self.browser
    local rows = {}
    local footer = 'r refresh    esc back'
    local status
    if browser.problem then
      status = { tone = 'error', text = browser.problem }
      footer = 'enter retry    esc back'
    elseif browser.list then
      for index, server in ipairs(browser.list.servers) do
        rows[index] = server_row(self, server, server.region or '-')
      end
      if #rows == 0 then
        status = { tone = 'warn', text = ('The list (%s) names no servers right now.'):format(browser.list.version) }
      else
        status = { tone = 'dim', text = ('%d servers    list %s    you fly %s'):format(
          #rows, browser.list.version, self.version) }
        footer = 'up/down select    enter join    r refresh    esc back'
      end
    end
    if browser.download then
      status = { tone = 'dim', text = 'Downloading the server list...' }
    end
    local view = list_view(self, 'servers', 'SERVER LIST', rows, footer)
    view.status = status
    return view
  end,
}

---------------------------------------------------------------------------------
-- LAN games
---------------------------------------------------------------------------------

SCREENS.lan = {
  enter = function(self)
    local scanner, problem = self.scan()
    self.lan = { scanner = scanner, problem = problem, servers = {} }
  end,

  leave = function(self)
    if self.lan.scanner then
      self.lan.scanner:close()
    end
    self.lan = nil
  end,

  update = function(self, elapsed)
    local scanner = self.lan.scanner
    if scanner then
      scanner:update(elapsed)
      self.lan.servers = scanner:servers()
    end
  end,

  key = function(self, key)
    local servers = self.lan.servers
    if BACK_KEYS[key] then
      close(self)
    elseif SELECT_KEYS[key] then
      if #servers > 0 then
        join(self, servers[math.min(self.cursor.lan, #servers)])
      end
    else
      move_cursor(self, 'lan', key, #servers)
    end
  end,

  view = function(self)
    local lan = self.lan
    local rows = {}
    for index, server in ipairs(lan.servers) do
      rows[index] = server_row(self, server, server.address)
    end
    local footer = #rows > 0 and 'up/down select    enter join    esc back' or 'esc back'
    local view = list_view(self, 'lan', 'LAN GAMES', rows, footer)
    if not lan.scanner then
      view.status = { tone = 'error', text = 'LAN discovery is unavailable: ' .. tostring(lan.problem) }
    elseif lan.scanner.problem then
      view.status = { tone = 'error', text = 'Cannot search the local network: ' .. lan.scanner.problem }
    elseif #rows == 0 then
      view.status = { tone = 'dim', text = 'Searching the local network...' }
    else
      view.status = { tone = 'dim', text = ('%d found on the local network'):format(#rows) }
    end
    return view
  end,
}

---------------------------------------------------------------------------------
-- Direct connect
---------------------------------------------------------------------------------

SCREENS.direct = {
  key = function(self, key)
    if key == 'escape' then
      close(self)
    elseif key == 'backspace' then
      self.typed = self.typed:sub(1, -2)
    elseif key == 'return' or key == 'kpenter' then
      local host, port = address.parse(self.typed, self.default_port)
      if not host then
        self.notice = { tone = 'error', text = port }
        return
      end
      local target = address.format(host, port)
      request(self, { type = 'join', address = target, name = target })
    end
  end,

  text = function(self, text)
    for character in text:gmatch('[%w%.%-:]') do
      if #self.typed < MAX_ADDRESS_LENGTH then
        self.typed = self.typed .. character
      end
    end
  end,

  view = function(self)
    local view = list_view(self, 'direct', 'DIRECT CONNECT', {}, 'type the address    enter connect    esc back')
    view.field = { label = 'Server address', text = self.typed }
    view.status = { tone = 'dim', text = ('HOST or HOST:PORT    the port defaults to %d'):format(self.default_port) }
    return view
  end,
}

---------------------------------------------------------------------------------
-- Frontend
---------------------------------------------------------------------------------

local function need(options, field, kind)
  if type(options[field]) ~= kind then
    error(("frontend: '%s' must be a %s, got %s"):format(field, kind, type(options[field])), 3)
  end
  return options[field]
end

-- options:
--   app            { name, tagline } shown on the splash screen
--   version        this client's release (util/version.lua)
--   options        the pilot options; must define 'vehicle', 'mode' and 'map'
--   drones, modes, maps   the catalogue (util/catalogue.lua)
--   default_port   game port assumed by direct connect
--   list           { url, refresh_interval } of the published server list
--   fetch, scan    network access, see the top of this file
--   splash         false to start on the main menu
function frontend.new(options)
  local self = setmetatable({
    app = need(options, 'app', 'table'),
    version = need(options, 'version', 'string'),
    options = need(options, 'options', 'table'),
    drones = need(options, 'drones', 'table'),
    modes = need(options, 'modes', 'table'),
    maps = need(options, 'maps', 'table'),
    default_port = need(options, 'default_port', 'number'),
    list = need(options, 'list', 'table'),
    fetch = need(options, 'fetch', 'function'),
    scan = need(options, 'scan', 'function'),
    setup = setup_menu.new(options.options),
    stack = {},
    cursor = {},
    requests = {},
    notice = nil,
    browser = { download = nil, list = nil, problem = nil, since_refresh = 0 },
    lan = nil,
    typed = '',
    time = 0,
    splash_time = 0,
  }, Frontend)
  if #self.drones == 0 or #self.modes == 0 then
    error('frontend: the catalogue needs at least one drone and one mode', 2)
  end
  if not chosen_drone(self) or not chosen_mode(self) then
    error('frontend: the chosen vehicle or mode is missing from the catalogue', 2)
  end
  if self.options:choice('map').map ~= nil and not chosen_map(self) then
    error('frontend: the chosen map is missing from the catalogue', 2)
  end
  open(self, options.splash == false and 'main' or 'splash')
  return self
end

local function current(self)
  return SCREENS[self.stack[#self.stack]]
end

-- The id of the screen on top: 'splash', 'main', 'drone', 'level', 'map', 'options',
-- 'multiplayer', 'servers', 'lan' or 'direct'.
function Frontend:screen()
  return self.stack[#self.stack]
end

-- Advances timers and network work. elapsed: seconds since the previous call.
function Frontend:update(elapsed)
  self.time = self.time + elapsed
  local screen = current(self)
  if screen.update then
    screen.update(self, elapsed)
  end
end

-- A key was pressed (engine key names).
function Frontend:key(key)
  self.notice = nil
  current(self).key(self, key)
end

-- Text was typed; only the direct-connect screen takes any.
function Frontend:text(text)
  local screen = current(self)
  if screen.text then
    screen.text(self, text)
  end
end

-- The current screen, described for drawing.
function Frontend:view()
  return current(self).view(self)
end

-- The oldest request not yet taken, or nil.
function Frontend:take_request()
  return table.remove(self.requests, 1)
end

-- Shows a message on the current screen until the player moves on. tone:
-- 'error', 'warn' or 'dim'. The app reports a failed join this way.
function Frontend:notify(tone, text)
  self.notice = { tone = tone, text = text }
end

-- Steps back out of the screens that hold something open (the LAN search and
-- its socket). Call when a flight starts and before quitting.
function Frontend:suspend()
  while #self.stack > 1 and current(self).leave do
    close(self)
  end
end

return frontend

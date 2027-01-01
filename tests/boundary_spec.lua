-- The load-bearing boundary: everything the headless server runs must load and
-- work with no graphics, audio or headset, and must never reach for them.

local lfs = require 'lfs'

local HEADLESS_DIRECTORIES = { 'src/sim', 'src/modes', 'src/util', 'src/ui' }
local HEADLESS_FILES = {
  'src/net/protocol.lua', 'src/net/server.lua', 'src/net/client.lua',
  'src/net/offline.lua', 'src/net/dedicated.lua', 'src/net/transport.lua',
  'src/net/address.lua', 'src/net/discovery.lua', 'src/net/lan.lua',
  'src/net/server_list.lua', 'src/net/http_fetch.lua',
}
local SIM_DIRECTORIES = { 'src/sim', 'src/modes' }

local FORBIDDEN_MODULES = { 'src%.render', 'src%.input', 'src%.bridge', 'src%.client' }
local FORBIDDEN_ENGINE = { 'lovr%.graphics', 'lovr%.audio', 'lovr%.headset' }

local function lua_files(directory, found)
  found = found or {}
  for entry in lfs.dir(directory) do
    if entry ~= '.' and entry ~= '..' then
      local path = directory .. '/' .. entry
      local kind = lfs.attributes(path, 'mode')
      if kind == 'directory' then
        lua_files(path, found)
      elseif entry:match('%.lua$') then
        found[#found + 1] = path
      end
    end
  end
  table.sort(found)
  return found
end

local function read(path)
  local file = assert(io.open(path, 'r'))
  local text = file:read('*a')
  file:close()
  return text
end

-- Source with comments removed, so the rule may be described in prose.
local function code_of(path)
  local text = read(path):gsub('%-%-%[%[.-%]%]', '')
  return (text:gsub('%-%-[^\n]*', ''))
end

local function module_name(path)
  return (path:gsub('%.lua$', ''):gsub('/init$', ''):gsub('/', '.'))
end

describe('headless boundary', function()
  local headless = {}
  for _, directory in ipairs(HEADLESS_DIRECTORIES) do
    lua_files(directory, headless)
  end
  for _, path in ipairs(HEADLESS_FILES) do
    headless[#headless + 1] = path
  end

  it('finds the source it is meant to guard', function()
    assert.is_true(#lua_files('src/sim') >= 5)
    assert.is_true(#lua_files('src/modes') >= 3)
    for _, path in ipairs(HEADLESS_FILES) do
      assert.is_not_nil(lfs.attributes(path), path .. ' is missing')
    end
  end)

  for _, path in ipairs(headless) do
    it(path .. ' never requires client-only modules', function()
      local code = code_of(path)
      for _, pattern in ipairs(FORBIDDEN_MODULES) do
        assert.is_nil(code:match("require%s*%(?%s*['\"]" .. pattern), path .. ' requires ' .. pattern)
      end
    end)

    it(path .. ' never touches graphics, audio or the headset', function()
      local code = code_of(path)
      for _, pattern in ipairs(FORBIDDEN_ENGINE) do
        assert.is_nil(code:match(pattern), path .. ' uses ' .. pattern)
      end
    end)
  end

  for _, directory in ipairs(SIM_DIRECTORIES) do
    for _, path in ipairs(lua_files(directory)) do
      it(path .. ' uses no engine API at all', function()
        assert.is_nil(code_of(path):match('lovr%.'), path .. ' reaches into the engine')
      end)

      it(path .. ' loads with no engine present', function()
        assert.is_nil(rawget(_G, 'lovr'))
        assert.has_no.errors(function() require(module_name(path)) end)
      end)
    end
  end

  it('runs a whole session of every mode with no engine present', function()
    local session = require 'src.sim.session'
    local settings = require 'tests.support.settings'
    for _, path in ipairs(lua_files('src/modes')) do
      local id = path:match('([%w_]+)%.lua$')
      if id ~= 'init' then
        local s = session.new({ mode = id, settings = settings.with() })
        local player = session.add_player(s, 'ann')
        for _ = 1, 600 do
          session.set_input(s, player, 0.6, 0.1, 0.1, 0)
          session.step(s)
        end
        assert.are.equal(600, s.world.tick)
      end
    end
  end)

  it('never lets rendering write simulation state', function()
    for _, path in ipairs(lua_files('src/render')) do
      local code = code_of(path)
      assert.is_nil(code:match('world%.spawn'), path)
      assert.is_nil(code:match('world%.despawn'), path)
      assert.is_nil(code:match('world%.place'), path)
      assert.is_nil(code:match('world%.step'), path)
      assert.is_nil(code:match('%.body%.[%w_]+%s*='), path .. ' assigns to a body')
    end
  end)
end)

describe('committed source hygiene', function()
  -- Spelled in halves so this file does not itself contain what it looks for.
  local MARKERS = { 'TO' .. 'DO', 'FIX' .. 'ME', 'XX' .. 'X', 'HA' .. 'CK' }
  local roots = { 'src', 'data', 'tests' }

  it('carries no placeholder markers', function()
    for _, root in ipairs(roots) do
      for _, path in ipairs(lua_files(root)) do
        local text = read(path)
        for _, marker in ipairs(MARKERS) do
          assert.is_nil(text:match('%f[%w]' .. marker .. '%f[%W]'), path .. ' contains ' .. marker)
        end
      end
    end
  end)
end)

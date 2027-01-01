-- Command-line parsing shared by conf.lua, the client and the dedicated server.

local args = {}

local OPTIONS = {
  ['--server']  = { key = 'server',  kind = 'flag' },
  ['--connect'] = { key = 'connect', kind = 'string' },
  ['--port']    = { key = 'port',    kind = 'number' },
  ['--mode']    = { key = 'mode',    kind = 'string' },
  ['--map']     = { key = 'map',     kind = 'string' },
  ['--name']    = { key = 'name',    kind = 'string' },
  ['--ticks']   = { key = 'ticks',   kind = 'number' },
  ['--vr']      = { key = 'vr',      kind = 'flag' },
  ['--capture'] = { key = 'capture', kind = 'string' },
}

function args.usage()
  return table.concat({
    'options:',
    '  --server            run the headless authoritative server',
    '  --connect HOST      join a server (HOST or HOST:PORT)',
    '  --port N            server port to listen on or connect to',
    '  --mode ID           game mode to run (server and offline play)',
    '  --map NAME          voxel map to fly instead of the mode\'s own, by its',
    '                      name in data/maps.lua (server and offline play)',
    '  --name NAME         pilot name shown to other players; with --server,',
    '                      the name the server goes by in server lists',
    '  --ticks N           quit after N simulation ticks',
    '  --vr                render to a VR headset instead of the screen',
    '  --capture FILE      with --ticks: save the last video frame as a PNG',
  }, '\n')
end

-- list: array of argument strings (the global `arg` under LÖVR). Returns a table
-- of the options that were present. Unknown options are an error.
function args.parse(list)
  local parsed = {}
  local i = 1
  while list and list[i] do
    local name = list[i]
    local option = OPTIONS[name]
    if not option then
      error(("unknown option '%s'\n%s"):format(tostring(name), args.usage()), 0)
    end
    if option.kind == 'flag' then
      parsed[option.key] = true
    else
      local value = list[i + 1]
      if value == nil then
        error(("option '%s' needs a value\n%s"):format(name, args.usage()), 0)
      end
      if option.kind == 'number' then
        local number = tonumber(value)
        if not number then
          error(("option '%s' needs a number, got '%s'"):format(name, value), 0)
        end
        value = number
      end
      parsed[option.key] = value
      i = i + 1
    end
    i = i + 1
  end
  return parsed
end

-- True when `flag` appears anywhere in the list. For conf.lua, which needs a
-- couple of switches before full parsing is appropriate.
function args.has(list, flag)
  local i = 1
  while list and list[i] do
    if list[i] == flag then
      return true
    end
    i = i + 1
  end
  return false
end

-- True when this process should run as the headless server: either the
-- FPV_PROFILE=server environment variable or the --server flag.
function args.is_server(list)
  return os.getenv('FPV_PROFILE') == 'server' or args.has(list, '--server')
end

return args

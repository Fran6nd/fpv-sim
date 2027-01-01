-- Entry point. Picks the profile and installs its LÖVR callbacks: the headless
-- authoritative server, or the client.

local args = require 'src.util.args'

local cli = args.parse(arg)

if args.is_server(arg) then
  require('src.net.dedicated').install(cli)
else
  require('src.client').install(cli)
end

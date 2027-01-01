-- Where the client finds the published list of public servers (the document
-- is described in src/net/server_list.lua; data/servers.example.json is a
-- sample of it).

return {
  -- The release pipeline (.github/workflows/release.yml) publishes servers.json
  -- as an asset on the rolling `nightly` release, so this address tracks the
  -- latest published list. Point it elsewhere to run a private list.
  list_url = 'https://github.com/Fran6nd/fpv-sim/releases/download/nightly/servers.json',

  -- Seconds after which an open server list screen downloads the list again.
  refresh_interval = 60,
}

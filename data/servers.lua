-- Where the client finds the published list of public servers (the document
-- is described in src/net/server_list.lua; data/servers.example.json is a
-- sample of it).

return {
  -- Set this to the HTTPS address the release pipeline publishes servers.json
  -- at. The value below is deliberately not a real address: the reserved
  -- `.invalid` domain never resolves, so until it is replaced the server list
  -- screen reports that the list cannot be downloaded.
  list_url = 'https://server-list.invalid/servers.json',

  -- Seconds after which an open server list screen downloads the list again.
  refresh_interval = 60,
}

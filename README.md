# FPV Sim

An FPV drone simulator on the [LÖVR](https://lovr.org) engine. Gameplay is Lua;
the same deterministic simulation runs in the client and in a headless
authoritative server.

- **Vehicles** — 5-inch freestyle quad, DJI Avata 2, 10-inch long-range quad.
  Each is one data file in `data/kinds/`, checked against published figures by
  the tests.
- **Modes** — gate race and parcel delivery. Each is one script in `src/modes/`
  plus its data in `data/modes/`.
- **Multiplayer** — authoritative server over ENet, client prediction.
- **Output** — the FPV view is rendered once into a fixed-format video target
  and shown on screen; `--vr` renders to a VR headset instead.

## Getting started

```bash
git clone --recurse-submodules git@github.com:Fran6nd/fpv-sim.git
cd fpv-sim
make lovr-client        # build the engine (several minutes, once)
make client             # fly
```

A prebuilt LÖVR 0.19 works too: `lovr .` (without LAN discovery, which needs
the `udp` module this repository builds into the engine).

The game opens on a splash screen, then the main menu: **Solo** starts an
offline flight with the drone and level picked under **Drone** and **Level**,
**Multiplayer** leads to the server list, LAN games and direct connect, and
**Options** is the setup screen. Arrow keys move, `Enter` chooses, `Esc` goes
back. **Level** picks the game mode and then the map to fly it on. Naming a
flight on the command line (`--mode`, `--map`, `--connect`, `--ticks`) skips
the menus.

On macOS the build also downloads MoltenVK, the Vulkan driver the engine needs
to open a window (pinned release, checksum verified), unless a Vulkan SDK is
installed.

## Flying

Keyboard flying has two styles, chosen in the setup screen:

| | Simple (default) | Acro |
|---|---|---|
| Behaviour | levels itself, holds height, stops when keys are released | direct stick control, nothing is held for you |
| Move / pitch and roll | `W` `A` `S` `D` | arrow keys |
| Up / down, throttle | `Space` / left `Shift` | `W` / `S` (throttle stays where you leave it) |
| Turn | `Q` / `E` | `A` / `D` |

A radio transmitter plugged in over USB takes over from the keyboard and always
flies acro. Channel mapping is in `data/input/radio.lua`.

`Tab` opens the setup screen (vehicle, keyboard style, video format, camera
field of view and tilt, on-screen display). `Esc` returns to the main menu.

## Multiplayer

```bash
make lovr-server                          # build the headless engine, once
make server ARGS="--mode delivery"        # host
make server ARGS="--mode race --map hills"   # host a mode on a picked map
make client ARGS="--connect 192.0.2.10"   # join
```

The server listens on UDP port 47420 unless `--port` says otherwise. `--name`
sets the name it goes by in server lists.

From the menus, a server is reached three ways:

- **Server list** — public servers, read from a `servers.json` document the
  release pipeline publishes. Its address is `list_url` in `data/servers.lua`;
  the document is described in `src/net/server_list.lua`, with a sample in
  `data/servers.example.json`. Servers released on another day than the client
  are flagged.
- **LAN games** — servers on the local network answer a broadcast probe on UDP
  port 47421 (`net.discovery` in `data/game.lua`; protocol in
  `src/net/discovery.lua`). The sockets come from the native `udp` module in
  `native/udp/`, which `make lovr-client` and `make lovr-server` build into the
  engine on Windows, macOS and Linux.
- **Direct connect** — type `HOST` or `HOST:PORT`.

## Versions

Client, server and server list carry a version of the shape `YYYY.MM.DD.n`:
the release date and the number of the build made that day
(`src/util/version.lua`). A release is stamped before packaging:

```bash
bash scripts/stamp-version.sh 2     # writes src/util/version_stamp.lua: 2027.03.14.2
```

The stamp is not kept in git. A working tree without one reports today's date
as `YYYY.MM.DD.0-dev`.

## Voxel maps and models

The voxel formats of Ace of Spades are read natively, in plain Lua:

- **`.vxl` maps** (512 x 512 columns, 64 voxels deep) serve as terrain. The
  simulation collides with the voxels, on the headless server and in client
  prediction alike: vehicles land on them, slide along them and crash into
  them.
  The client draws them from meshes it builds chunk by chunk during the first
  seconds of a flight, nearest the pilot first.
- **`.kv6` models** are parsed into the same voxel structure, and both formats
  can be turned into triangle meshes (`src/util/voxel_mesh.lua`).

A mode selects its map in its data file, `data/modes/<id>.lua`:

```lua
map = {
  file = 'assets/maps/hills.vxl',
  voxel_size = 0.5,                        -- metres per voxel
  origin = { x = -128, y = 32, z = -128 }, -- world position of the map's top corner
},
```

The map's X runs along world X, its Y along world Z, and its Z, which points
down in the file, along world -Y: `origin.y` is the height of the map's top
layer, so the values above centre a half-metre map on the world origin with
its lowest level on the ground. Modes reach the terrain as `ctx.world.terrain`
and ask `ctx.ground_height(x, z)` where the surface is. A mode without a `map`
entry flies over the flat ground only.

Any mode can also be flown on a map picked by name, which replaces the mode's
own: in the **Level** menu for a solo flight, or with `--map NAME` for a
server or a flight started from the command line. A server tells joining
clients which map it picked, so they predict on the same terrain. The maps
that can be picked and their placement are listed in `data/maps.lua`; a new
one needs its `.vxl` file in `assets/maps/`, an entry there and a choice under
the `map` option in `data/options.lua`.

`assets/maps/hills.vxl` is a demo map: hills around a flat field with pillars,
arches, a ring and a tower to fly through. The shipped modes name no map of
their own; picked, `hills` puts their courses on its field.

## Development

```bash
bash scripts/install-hooks.sh   # once per clone
bash scripts/setup-dev.sh       # once: test runner into .tools/ (needs luarocks, LuaJIT)
make check                      # unit tests + headless server run
```

Contribution rules, repository layout and the game mode contract are in the
engineering guide at the repository root.

## Releases

Pushing a tag `vX.Y.Z` publishes a release with the game archive (`.lovr`) and
self-contained server bundles for Linux and macOS. The `nightly` pre-release is
rebuilt from the default branch every night.

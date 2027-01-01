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

A prebuilt LÖVR 0.19 works too: `lovr .`

On macOS the engine built here needs a Vulkan loader to open a window: install
the Vulkan SDK, or run the game with a prebuilt LÖVR app, which bundles one
(`make client LOVR=/path/to/lovr.app/Contents/MacOS/lovr`). The headless server
needs neither.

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
field of view and tilt, on-screen display). `Esc` quits.

## Multiplayer

```bash
make lovr-server                          # build the headless engine, once
make server ARGS="--mode delivery"        # host
make client ARGS="--connect 192.0.2.10"   # join
```

The server listens on UDP port 47420 unless `--port` says otherwise.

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

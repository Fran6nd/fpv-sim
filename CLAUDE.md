# CLAUDE.md

Engineering guide for this repository. Any agent or human contributor reads this
before writing code or committing. These rules are not suggestions: CI and the git
hooks in `.githooks/` enforce the hard ones.

---

## 1. Project

An FPV simulator built on **LÖVR** (Lua, LuaJIT, Vulkan backend). The renderer is
LÖVR; gameplay and game modes are scripted in Lua; performance-critical paths and
the goggles video bridge are native modules.

Game modes are **data-and-script driven** and interchangeable: parcel delivery, FPV
race, motojet, kamikaze drone, rolling drone, multiplayer, and more to come. Adding a
mode must never require touching the engine core.

Two build targets, one codebase:
- **Client** — full LÖVR runtime (graphics, audio, headset/pose, input).
- **Headless server** — the same simulation core with graphics, audio and headset
  modules disabled. Authoritative simulation and netcode only. **This target must
  always build and run.** See §5.

---

## 2. Hard rules (enforced)

1. **No references to Claude, AI, or any assistant in commits.** Not in commit
   messages, not in code, comments, filenames, or docs (except the governance files
   that define this policy). Enforced by `.githooks/commit-msg` and
   `.githooks/pre-commit`. Do not bypass with `--no-verify`.
2. **The headless server target must build.** A change that breaks `make server`
   (or the server profile) is not done. CI builds both targets.
3. **No placeholders, stubs, quick fixes, or hacks in committed work.** No `TODO`,
   `FIXME`, `XXX`, `HACK`, no commented-out code, no "temporary" branches, no
   `error("not implemented")` left behind, no magic numbers standing in for real
   logic. If something genuinely cannot be finished, it does not get committed to a
   mainline branch — open an issue instead.

If a rule blocks you, fix the work so it complies. Do not weaken the rule.

---

## 3. Repository layout

```
main.lua              Entry point; installs the client or the headless server
conf.lua              LÖVR config; selects module set by profile (client/server)
src/
  client.lua          CLIENT ONLY. Wires input, game and renderer into lovr callbacks
  sim/                Deterministic simulation core — PURE LUA, no lovr.graphics/
                      audio/headset. Shared by client and headless server.
    flight.lua        Drone/vehicle flight dynamics (rates, acro, motors)
    assist.lua        Self-levelling assisted flight on top of flight.lua
    performance.lua   Measures a vehicle's top speed, climb, hover from the model
    world.lua         Entities, collision queries, world state
    terrain.lua       Voxel terrain from a .vxl map: collision, height, ray casts
    maps.lua          Which map a game flies: the mode's own or one picked by name
    session.lua       Authoritative loop: world + mode + players, one fixed tick
    context.lua       The `ctx` handed to modes (§6)
    replication.lua   Snapshot/delta model for networking
  modes/              One file per game mode. Implements the mode contract (§6).
    race.lua  delivery.lua  ...
  net/                ENet transport, authoritative server loop, client prediction,
                      offline (in-process) game, dedicated server wiring; the
                      server-list fetch, LAN discovery protocol and address parsing
  ui/                 CLIENT ONLY. Frontend state machine (splash, menus, pickers).
  render/             CLIENT ONLY. Video target, scene, HUD, menu drawing. Never
                      imported by sim/.
  input/              CLIENT ONLY. Keyboard and radio mapping.
  bridge/             Native module boundary (joystick/radio I/O, goggles video link)
  util/               Math helpers, logging, config loading, wire encoding, options,
                      file reading, voxel formats (.kv6 models, .vxl maps) and mesh
                      generation, the data catalogue, JSON reader and app version
data/                 Everything tunable, as Lua tables validated at load:
  game.lua            Tick rate, world constants, network settings
  kinds/              One file per entity kind (vehicles: quad5, avata2, ten_inch)
  modes/              One file per mode (tracks, layouts, rules)
  maps.lua            Voxel maps a flight can be moved onto, and their placement
  input/              Keyboard, radio and assisted-flight mappings
  options.lua         Pilot options shown in the in-app setup screen
  servers.lua         Server-list URL and refresh interval for the frontend
native/               C/C++ native modules (hot paths, bridge)
  udp/                Cross-platform UDP socket module for LAN discovery
  goggles_encoder/    Cross-platform H.264 encoder for the goggles video feed
                      (VideoToolbox / Media Foundation / VAAPI). A plugin of
                      the client engine, loaded with `require`. Client only.
assets/               .glb models, shaders, audio
  maps/               Voxel maps (.vxl) a mode can name as its terrain
  models/             Entity models, written by scripts/build-models.py
tests/                busted specs; sim/ and modes/ must be testable headless
  fixtures/           Small binary files the specs parse
  support/            Helpers shared by specs
vendor/lovr/          LÖVR engine, git submodule pinned to a release tag
.githooks/            Git hooks and tree scan (commit policy)
scripts/              Build, test, packaging, hook install, model generation
```

**The load-bearing boundary:** `src/sim/` and `src/modes/` must never `require` a
client-only module (`render/`, `input/`) or call `lovr.graphics`, `lovr.audio`,
`lovr.headset`. This is what makes the headless server possible. A unit test asserts
it (§7).

---

## 4. Build & run

```bash
git submodule update --init --recursive   # once per clone: fetch the engine

# Engine binaries, built from vendor/lovr
make lovr-client            # full runtime            -> build/client/
make lovr-server            # trimmed headless build  -> build/server/

# Client (desktop, full runtime)
make client                 # or: <lovr> .
make client ARGS="--connect HOST"   # join a server
make client ARGS="--vr"             # render to a VR headset
make client ARGS="--mode race --map hills"   # fly a mode on a map from data/maps.lua

# Headless server
make server                 # trimmed binary, server profile
<lovr> . --server           # same with any LÖVR binary, profile chosen at runtime

# Checks
bash scripts/setup-dev.sh   # once: install the test runner into .tools/
make test                   # unit tests (busted on LuaJIT)
make server-check           # prove the headless target runs
make check                  # both; what CI requires
```

Command-line options are defined in `src/util/args.lua`.

`conf.lua` reads the profile and disables modules for the server:

```lua
-- conf.lua (sketch)
function lovr.conf(t)
  local server = (os.getenv('FPV_PROFILE') == 'server')
  t.modules.graphics = not server
  t.modules.audio    = not server
  t.modules.headset  = not server
  t.window           = server and nil or t.window
  -- physics, math, timer, thread, filesystem, event stay on for both
end
```

Two ways to ship the server: run the stock LÖVR binary with the server profile
(simplest), or compile a **trimmed LÖVR build** with graphics/audio/headset compiled
out for a smaller, dependency-light server binary. Keep both working; document any
new build flag in `scripts/` and the Makefile, never only in your head.

---

## 5. Headless server: non-negotiable

The authoritative simulation runs on the server with no display. Therefore:

- All game logic that decides outcomes lives in `src/sim/` and `src/modes/` and runs
  identically with graphics off.
- Rendering, audio and pose are **consumers** of simulation state, never producers of
  it. The client draws what the sim says; it does not compute authoritative state in
  `render/`.
- Networking is authoritative-server + client prediction. The server loop steps the
  sim at a fixed timestep; clients interpolate/predict.
- Fixed timestep for the sim (e.g. accumulator in `lovr.update`); never tie game
  logic to render frame rate.
- If you add a feature, add it to the sim first and prove it runs under the server
  profile before wiring any visuals.

A feature that only works with the window open is a bug, not a feature.

---

## 6. Game mode contract

Every mode in `src/modes/` returns a table implementing the same interface, so modes
are interchangeable and the core never special-cases one:

```lua
return {
  id = 'race',
  -- called once when the mode starts, on server and client
  load = function(ctx) end,
  -- fixed-timestep simulation step (server authoritative; client for prediction)
  step = function(ctx, dt) end,
  -- authoritative event handling (scoring, win/lose), server only
  on_event = function(ctx, event) end,
  -- client-only presentation hook (HUD, gates, markers); nil on the server
  draw = function(ctx, pass) end,
  -- returns true when the mode is over, plus a result payload
  finished = function(ctx) return false end,
}
```

`ctx` exposes the sim world, spawn/query helpers, and config — never raw engine
globals. Adding "drone kamikaze" or "rolling drone" means adding one file that
fulfils this contract, nothing else. If a new mode needs something the contract
can't express, extend the contract deliberately (and update every mode), don't reach
around it.

---

## 7. Code quality bar

- **Maintainable over clever.** Clear names, small functions, one responsibility.
  A reviewer should understand a function without running it.
- **No dead ends in committed code:** no `TODO`/`FIXME`/`HACK`/`XXX`, no
  commented-out blocks, no unreachable branches, no "temporary" globals.
- **No silent failure.** Validate inputs; fail loud with context in development.
  Never swallow errors with an empty `pcall`.
- **LÖVR/LuaJIT specifics:**
  - Keep per-frame allocations out of hot loops — reuse `lovr.math` temporaries
    (`vec3`, `quat`) and pooled tables; avoid creating garbage every `update`.
  - Hot numeric paths (flight integration, many-entity updates) belong in LuaJIT-
    friendly plain Lua or in a `native/` module — never in code paths full of table
    churn.
  - Load models once (`lovr.graphics.newModel`) and cache; never per frame.
  - `render/` uses Pass objects passed into `draw`; don't hold stale passes.
- **Determinism:** the sim must not depend on frame rate, wall-clock time, or
  unordered table iteration for anything replicated. Sort before you iterate when
  order matters.
- **Tests:** `src/sim/` and `src/modes/` are covered by `busted` specs that run
  headless in CI. One spec asserts that `sim/` and `modes/` load with graphics
  disabled and never reference client-only modules.
- **Native modules:** documented build, no leaked handles, explicit ownership of the
  render-target texture handed to the goggles bridge.

"Done" means: builds (both targets), tests pass, hooks pass, no rule in §2 violated.

---

## 8. Git & commit policy

- Conventional, descriptive messages focused on **what changed and why**. Example:
  `feat(modes): add rolling-drone ground contact model`.
- **Never** mention assistants, AI, model names, or add attribution/"generated by"
  trailers or robot emoji. The `commit-msg` hook strips known attribution trailers
  and rejects any remaining forbidden term; the `pre-commit` hook scans staged
  changes for the same terms.
- Work on the default branch is branched first; commit/push only what builds.

### Installing the hooks (once per clone)

```bash
bash scripts/install-hooks.sh      # sets core.hooksPath to .githooks
```

CI runs `.githooks/check-tree.sh`, which applies the same rules to every tracked
file rather than to one commit.

The forbidden-term list lives in `.githooks/forbidden-terms.txt` (one term per
line, matched as whole words, case-insensitive). The governance files themselves
(`CLAUDE.md`, `.githooks/**`) are excluded from the scan so the policy can describe
itself. Edit the list there; both hooks pick it up.

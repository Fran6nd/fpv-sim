# Third-party notices

This project redistributes, or builds on, the software listed below. Each item
keeps its own license; the full license texts live in the sources named (for the
engine and its dependencies, under `vendor/lovr/`). This file is a summary for
compliance, not a substitute for those texts.

The project itself has not yet chosen a license (see **Project license**, below).

---

## Shipped in, or linked into, the built binaries

These are compiled into the LÖVR runtime this project builds (`make lovr-client`
/ `make lovr-server`) and are therefore distributed with any release.

| Component | Role | License | Text |
|---|---|---|---|
| LÖVR | engine (renderer, runtime) | MIT | `vendor/lovr/LICENSE` |
| LuaJIT | Lua VM the engine runs | MIT | `vendor/lovr/deps/luajit/COPYRIGHT` |
| Jolt Physics (via joltc) | physics | MIT | `vendor/lovr/deps/joltc/LICENSE` |
| ENet + lua-enet | UDP networking transport | MIT | `vendor/lovr/plugins/lua-enet/enet/LICENSE`, `vendor/lovr/plugins/lua-enet/` |
| lovr-http | HTTP client (server list fetch) | MIT | `vendor/lovr/plugins/lovr-http/LICENSE` |
| msdfgen | font atlas generation | MIT | `vendor/lovr/deps/msdfgen/LICENSE.txt` |
| glslang | shader compilation | BSD-3-Clause (bundles Apache-2.0 components) | `vendor/lovr/deps/glslang/LICENSE.txt` |
| Vulkan-Headers | graphics API headers | Apache-2.0 OR MIT | `vendor/lovr/deps/vulkan-headers/LICENSE.md` |

### Client-only components

Compiled into the full client runtime; the trimmed headless server build omits
graphics/audio/headset and does not link these.

| Component | Role | License | Text |
|---|---|---|---|
| GLFW | window / input (desktop) | Zlib/libpng | `vendor/lovr/deps/glfw/LICENSE.md` |
| OpenXR loader | VR headset support (`--vr`) | Apache-2.0 | `vendor/lovr/deps/openxr/LICENSE` |
| Steam Audio (phonon) | spatial audio | Apache-2.0 | `vendor/lovr/deps/phonon/LICENSE.md` |

The goggles video encoder (`native/goggles_encoder`) is this project's own code,
built as a plugin of the client runtime; the headless server build omits it.
It encodes the FPV view to H.264 using the **operating system's** encoder only —
VideoToolbox on macOS, Media Foundation on Windows, VAAPI on Linux — and vendors
no codec. On Linux it links dynamically at runtime to the system's libva and
libva-drm (MIT), which are not distributed with this project.

### Fetched at build time

| Component | Role | License | Text |
|---|---|---|---|
| MoltenVK | Vulkan-on-Metal driver, macOS client only | Apache-2.0 | downloaded and placed beside the client binary by `scripts/fetch-moltenvk.sh`, which also copies its `LICENSE` next to the binary |

### Present in the engine tree but not linked by this project

- **Luau** (MIT, `vendor/lovr/deps/luau/LICENSE.txt`) — an alternative Lua VM the
  engine can use; this project builds with LuaJIT, so Luau is not compiled in.
- **Tracy** (BSD-3-Clause, `vendor/lovr/deps/tracy/LICENSE`) — a profiler,
  compiled out of release builds.

---

## Development-only (not distributed)

Used to build or test the project; not shipped in any binary or release artifact.

| Component | Role | License |
|---|---|---|
| busted, luarocks, PUC Lua 5.1 | headless unit-test toolchain (`.tools/`) | MIT |
| voxel tool (`../voxel-mcp`) | external CLI used only to generate `tests/fixtures/*.kv6` and the demo map during development | GPL-3.0 |

**On the voxel tool and GPL-3.0:** this project's `.kv6` and `.vxl` readers
(`src/util/kv6.lua`, `src/util/vxl.lua`) are a clean-room reimplementation written
from the public Ace of Spades file formats, not derived from or copied out of the
GPL-3.0 tool's source. The tool is run only at development time to produce fixture
bytes and the demo map; none of its code is distributed with this project, so its
copyleft terms do not attach to this project's distribution. Keep it that way: do
not vendor or copy that tool's source into this repository.

---

## External goggles helper — NOT vendored, NOT distributed

Live video to DJI Goggles 3 is produced by a **separate, user-supplied** helper
program (shramko-goggles-link, **AGPL-3.0-or-later**). This project does **not**
bundle, vendor, link, or redistribute it. The app only invokes whatever helper the
user installs and points it at, through the configurable command lines in
`data/input/goggles.lua` (driven by `src/bridge/goggles_link.lua`). The helper runs
as an independent process across a command-line / process boundary.

This separation is deliberate, for two reasons:

1. **License.** AGPL-3.0 is strong copyleft with a network-use clause. Vendoring the
   helper as a submodule, bundling it in a release, or linking its code would raise
   the question of whether this project becomes a combined/derivative work subject
   to AGPL terms. Invoking a separate program at arm's length (mere aggregation)
   keeps the two as distinct programs and avoids pulling AGPL obligations onto this
   project or its releases.
2. **Scope.** The helper performs privileged, device-specific setup on the goggles
   that this project neither reproduces nor ships. Orchestrating a user-installed
   tool — rather than embedding it — is the right boundary regardless of license.

**Recommendation: do not add the helper as a git submodule and do not ship it with
releases.** Document, for users, that they install it themselves and set the helper
command in `data/input/goggles.lua`.

---

## Project license

This repository does **not** yet contain a `LICENSE` file. Choosing one is the
owner's decision. Note that as long as the AGPL goggles helper above stays an
external, user-supplied program (not vendored, not bundled), the owner is free to
license this project under any terms, permissive or otherwise — the helper's AGPL
terms do not reach a project that merely invokes it as a separate process.

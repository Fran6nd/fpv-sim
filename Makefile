# Build, run and verification entry points. Engine binaries are built from the
# vendored LÖVR submodule (vendor/lovr) by scripts/build-lovr.sh.

# Engine binary used by `make client`; override with `make client LOVR=/path/to/lovr`.
LOVR ?= build/client/bin/lovr
# Engine binary used by the server targets; defaults to the trimmed headless build.
SERVER_LOVR ?= build/server/bin/lovr
# Extra command-line arguments passed to the game by `client` and `server`.
ARGS ?=
# Simulation ticks `server-check` runs before the server stops on its own.
SERVER_CHECK_TICKS := 600
# Number of this build among the day's builds, for `make stamp`.
BUILD ?= 0

.PHONY: lovr-client lovr-server goggles-encoder client server server-check test hooks check models stamp

# Build the full LÖVR runtime (all modules) into build/client/, with the
# plugins the game loads: enet, http, and this repository's native/udp and
# native/goggles_encoder (the goggles video encoder, client only).
lovr-client:
	bash scripts/build-lovr.sh client

# Build and run the native tests of the goggles video encoder
# (native/goggles_encoder) on their own, without the engine. The module the
# client loads is built by `lovr-client`, not here.
goggles-encoder:
	bash scripts/build-goggles-encoder.sh

# Build the trimmed headless LÖVR runtime (no graphics, audio, headset) into
# build/server/, with the enet and native/udp plugins.
lovr-server:
	bash scripts/build-lovr.sh server

# Run the game with the client binary.
client:
	$(LOVR) . $(ARGS)

# Run the headless authoritative server.
server:
	FPV_PROFILE=server $(SERVER_LOVR) . --server $(ARGS)

# Run the headless server for a fixed number of ticks; fails if it exits non-zero.
server-check:
	FPV_PROFILE=server $(SERVER_LOVR) . --server --ticks $(SERVER_CHECK_TICKS)

# Run the unit tests on LuaJIT (settings in .busted; runner set up by scripts/setup-dev.sh).
test:
	bash scripts/test.sh

# Point git at the repository hooks in .githooks/.
hooks:
	bash scripts/install-hooks.sh

# Run everything CI requires: unit tests, then the headless server check.
check: test server-check

# Rebuild the 3D models in assets/models/ from scripts/build-models.py.
models:
	python3 scripts/build-models.py

# Stamp the release version YYYY.MM.DD.BUILD into src/util/version_stamp.lua.
stamp:
	bash scripts/stamp-version.sh $(BUILD)

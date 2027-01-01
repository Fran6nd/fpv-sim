#!/usr/bin/env bash
# Run the unit tests on LuaJIT. Extra arguments go to busted, for example:
#   bash scripts/test.sh tests/flight_spec.lua
#
# busted is taken from .tools/ when scripts/setup-dev.sh installed it there,
# otherwise from the system Lua 5.1 module path. Set LUAJIT to pick the binary.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

luajit="${LUAJIT:-luajit}"
command -v "$luajit" >/dev/null || { echo "test: '$luajit' not found; install LuaJIT" >&2; exit 1; }

tree="$root/.tools"
if [ -d "$tree/share/lua/5.1" ]; then
  export LUA_PATH="$tree/share/lua/5.1/?.lua;$tree/share/lua/5.1/?/init.lua;;"
  export LUA_CPATH="$tree/lib/lua/5.1/?.so;;"
fi

if ! "$luajit" -e "require('busted.runner')" >/dev/null 2>&1; then
  echo "test: busted is not installed for LuaJIT; run: bash scripts/setup-dev.sh" >&2
  exit 1
fi

exec "$luajit" scripts/run-tests.lua "$@"

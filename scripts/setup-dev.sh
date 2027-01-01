#!/usr/bin/env bash
# Install the test runner (busted) into .tools/ inside the repository, built
# for LuaJIT. Needs luarocks and LuaJIT with its headers. Nothing is installed
# outside the repository.
#
# Environment:
#   LUAROCKS         luarocks command (default: luarocks)
#   LUAJIT           LuaJIT binary (default: luajit)
#   LUAJIT_INCLUDE   directory holding LuaJIT's lua.h (default: found next to
#                    the binary, in ../include/luajit-2.1)
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
luarocks="${LUAROCKS:-luarocks}"
luajit="${LUAJIT:-luajit}"

command -v "$luarocks" >/dev/null || { echo "setup-dev: '$luarocks' not found; install luarocks" >&2; exit 1; }
luajit_path="$(command -v "$luajit")" || { echo "setup-dev: '$luajit' not found; install LuaJIT" >&2; exit 1; }

include="${LUAJIT_INCLUDE:-$(dirname "$(dirname "$luajit_path")")/include/luajit-2.1}"
[ -f "$include/lua.h" ] || {
  echo "setup-dev: no lua.h in '$include'; set LUAJIT_INCLUDE to LuaJIT's include directory" >&2
  exit 1
}

"$luarocks" --lua-version 5.1 --tree "$root/.tools" install busted \
  LUA_INCDIR="$include" LUA="$luajit_path"

echo "busted installed in $root/.tools; run the tests with: make test"

#!/usr/bin/env bash
# Build release archives into dist/.
#
# Usage: scripts/package.sh game|server VERSION
#
#   game    dist/fpv-sim-VERSION.lovr
#           The game as a LÖVR archive: run it with `lovr fpv-sim-VERSION.lovr`.
#   server  dist/fpv-sim-server-VERSION-OS-ARCH.tar.gz
#           Self-contained headless server: the trimmed engine built by
#           `scripts/build-lovr.sh server`, the game archive and a launcher.
#           Unpack and run `./run-server.sh [options]`.
set -euo pipefail

usage() {
  echo "usage: $(basename "$0") game|server VERSION" >&2
  exit 2
}

[ "$#" -eq 2 ] || usage
target="$1"
version="$2"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dist="$root/dist"
game_archive="$dist/fpv-sim-$version.lovr"
mkdir -p "$dist"

# The game archive holds exactly what the engine loads: entry points, source
# and data, plus assets once there are any.
build_game() {
  local parts=(main.lua conf.lua src data)
  if [ -d "$root/assets" ]; then
    parts+=(assets)
  fi
  rm -f "$game_archive"
  (cd "$root" && zip -q -r -X "$game_archive" "${parts[@]}" -x '*.DS_Store')
}

build_server() {
  local engine="$root/build/server/bin"
  if [ ! -x "$engine/lovr" ]; then
    echo "package: no server engine in $engine; run: make lovr-server" >&2
    exit 1
  fi
  build_game

  local os arch name stage
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m)"
  name="fpv-sim-server-$version-$os-$arch"
  stage="$(mktemp -d)"
  mkdir -p "$stage/$name"
  cp -R "$engine" "$stage/$name/bin"
  cp "$game_archive" "$stage/$name/fpv-sim.lovr"
  cat > "$stage/$name/run-server.sh" <<'LAUNCHER'
#!/usr/bin/env bash
# Starts the headless server. Options (--port, --mode, ...) are passed through.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FPV_PROFILE=server exec "$here/bin/lovr" "$here/fpv-sim.lovr" --server "$@"
LAUNCHER
  chmod +x "$stage/$name/run-server.sh"
  tar -C "$stage" -czf "$dist/$name.tar.gz" "$name"
  rm -rf "$stage"
  echo "$dist/$name.tar.gz"
}

case "$target" in
  game)
    build_game
    echo "$game_archive"
    ;;
  server)
    build_server
    ;;
  *)
    usage
    ;;
esac

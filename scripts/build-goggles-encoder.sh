#!/usr/bin/env bash
# Builds and runs the native tests of the goggles video encoder
# (native/goggles_encoder): the platform-independent unit tests, and a loopback
# test that encodes frames with the operating system's encoder and receives
# the stream on a local socket.
#
# Usage: scripts/build-goggles-encoder.sh
#
# This does not produce the module the client loads. The encoder is a plugin
# of the client engine, built and placed next to the binary by
# `scripts/build-lovr.sh client`; this script compiles the same sources on
# their own, so they can be tested without building the engine. Nothing is
# installed.
#
# The H.264 encoder comes from the operating system, so nothing is downloaded:
#   macOS    VideoToolbox; needs only the Xcode command line tools
#   Windows  Media Foundation; needs a C compiler (Visual Studio or MinGW-w64)
#            and is run from a bash shell such as Git Bash
#   Linux    VAAPI; needs the libva development files (Debian/Ubuntu:
#            `apt-get install libva-dev pkg-config`). Without them the unit
#            tests still run and the loopback test is skipped.
#
# Output: build/native/goggles_encoder/ (test programs only)
#
# Environment:
#   BUILD_TYPE  CMake build type (default: Release)
#   GENERATOR   CMake generator (default: Ninja when installed, else CMake's;
#               always CMake's own on Windows)
set -euo pipefail

[ "$#" -eq 0 ] || { echo "usage: $(basename "$0")" >&2; exit 2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$repo_root/native/goggles_encoder"
build_dir="$repo_root/build/native/goggles_encoder"
build_type="${BUILD_TYPE:-Release}"

cmake_args=(
  -S "$source_dir"
  -B "$build_dir"
  -DCMAKE_BUILD_TYPE="$build_type"
)

# Ninja is the default where it is installed, except on Windows: there it only
# finds the compiler from a Visual Studio developer prompt, while CMake's own
# default, the Visual Studio generator, finds it from any shell.
on_windows() {
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) return 0 ;;
    *) return 1 ;;
  esac
}
generator="${GENERATOR:-}"
if [ -z "$generator" ] && ! on_windows && command -v ninja >/dev/null 2>&1; then
  generator="Ninja"
fi
if [ -n "$generator" ]; then
  cmake_args+=(-G "$generator")
fi

cmake "${cmake_args[@]}"
cmake --build "$build_dir" --config "$build_type"
ctest --test-dir "$build_dir" --build-config "$build_type" --output-on-failure

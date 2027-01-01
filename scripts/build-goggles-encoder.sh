#!/usr/bin/env bash
# Builds the goggles video encoder (native/goggles_encoder), runs its tests and
# places the library next to the client engine binary, where the client looks
# for it (src/bridge/goggles_encoder.lua).
#
# Usage: scripts/build-goggles-encoder.sh
#
# The H.264 encoder comes from the operating system, so nothing is downloaded:
#   macOS    VideoToolbox; needs only the Xcode command line tools
#   Windows  Media Foundation; needs a C compiler (Visual Studio or MinGW-w64)
#            and is run from a bash shell such as Git Bash
#   Linux    VAAPI; needs the libva development files (Debian/Ubuntu:
#            `apt-get install libva-dev pkg-config`). Without them the library
#            is still built, but reports the encoder as unavailable when used.
#
# Output: build/client/bin/goggles_encoder.{dylib,so,dll}
#
# Environment:
#   BUILD_TYPE  CMake build type (default: Release)
#   GENERATOR   CMake generator (default: Ninja when installed, else CMake's)
#   SKIP_TESTS  set to 1 to build without running the tests
set -euo pipefail

[ "$#" -eq 0 ] || { echo "usage: $(basename "$0")" >&2; exit 2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source_dir="$repo_root/native/goggles_encoder"
build_dir="$repo_root/build/native/goggles_encoder"
install_dir="$repo_root/build/client/bin"
build_type="${BUILD_TYPE:-Release}"

cmake_args=(
  -S "$source_dir"
  -B "$build_dir"
  -DCMAKE_BUILD_TYPE="$build_type"
)

generator="${GENERATOR:-}"
if [ -z "$generator" ] && command -v ninja >/dev/null 2>&1; then
  generator="Ninja"
fi
if [ -n "$generator" ]; then
  cmake_args+=(-G "$generator")
fi

cmake "${cmake_args[@]}"
cmake --build "$build_dir" --config "$build_type"

if [ "${SKIP_TESTS:-0}" != 1 ]; then
  ctest --test-dir "$build_dir" --build-config "$build_type" --output-on-failure
fi

cmake --install "$build_dir" --config "$build_type" --prefix "$install_dir"

if ! ls "$install_dir"/goggles_encoder.* >/dev/null 2>&1; then
  echo "build finished but the library is missing from $install_dir" >&2
  exit 1
fi
ls "$install_dir"/goggles_encoder.*

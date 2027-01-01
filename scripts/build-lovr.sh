#!/usr/bin/env bash
# Builds a LÖVR engine binary from the vendored submodule at vendor/lovr.
#
# Usage: scripts/build-lovr.sh client|server
#
#   client  Full runtime: every LÖVR module, Vulkan renderer, audio, OpenXR.
#           Output: build/client/bin/lovr
#   server  Trimmed headless runtime: the graphics, audio and headset modules
#           are compiled out, together with the libraries only they use
#           (glslang, the Vulkan backend, Steam Audio, OpenXR).
#           Output: build/server/bin/lovr
#
# Both targets build the lua-enet plugin and place it next to the executable,
# which is where LÖVR resolves `require 'enet'`.
#
# Environment:
#   BUILD_TYPE  CMake build type (default: Release)
#   JOBS        Parallel compile jobs (default: number of logical cores)
#   GENERATOR   CMake generator (default: Ninja when installed, else CMake's)
set -euo pipefail

usage() {
  echo "usage: $(basename "$0") client|server" >&2
  exit 2
}

[ "$#" -eq 1 ] || usage
target="$1"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lovr_src="$repo_root/vendor/lovr"
build_dir="$repo_root/build/$target"
build_type="${BUILD_TYPE:-Release}"

if [ ! -f "$lovr_src/CMakeLists.txt" ] || [ ! -f "$lovr_src/plugins/lua-enet/CMakeLists.txt" ]; then
  echo "vendor/lovr is not checked out. Run:" >&2
  echo "  git submodule update --init --recursive" >&2
  exit 1
fi

cpu_count() {
  if command -v nproc >/dev/null 2>&1; then
    nproc
  else
    sysctl -n hw.logicalcpu
  fi
}
jobs="${JOBS:-$(cpu_count)}"

cmake_args=(
  -S "$lovr_src"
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

case "$target" in
  client)
    # Stock configuration: all modules and every bundled plugin.
    ;;
  server)
    cmake_args+=(
      -DLOVR_ENABLE_GRAPHICS=OFF
      -DLOVR_ENABLE_AUDIO=OFF
      -DLOVR_ENABLE_HEADSET=OFF
      # Only the graphics module uses the shader compiler and the GPU backend.
      -DLOVR_USE_GLSLANG=OFF
      -DLOVR_USE_VULKAN=OFF
      # Only the audio module uses Steam Audio.
      -DLOVR_USE_STEAM_AUDIO=OFF
      # The netcode needs enet and nothing else; skip the other plugins.
      "-DLOVR_PLUGINS=$lovr_src/plugins/lua-enet"
      # Works around a LÖVR source file that does not compile with graphics
      # off; see the comment in the included file.
      "-DCMAKE_PROJECT_lovr_INCLUDE=$repo_root/scripts/lovr-server-overrides.cmake"
    )
    # GLFW stays enabled on purpose: LÖVR's macOS platform layer
    # (src/core/os_macos.c) calls into it unconditionally, so the engine does
    # not link without it. The server never opens a window (conf.lua sets
    # t.window to nil), so GLFW is never initialised at runtime.
    ;;
  *)
    usage
    ;;
esac

cmake "${cmake_args[@]}"
cmake --build "$build_dir" --config "$build_type" --parallel "$jobs"

exe="$build_dir/bin/lovr"
if [ ! -x "$exe" ]; then
  echo "build finished but $exe is missing" >&2
  exit 1
fi

# LÖVR loads plugins from the executable's directory; fail here rather than at
# the first `require 'enet'` if the plugin did not land there.
if ! ls "$(dirname "$exe")"/enet.* >/dev/null 2>&1; then
  echo "lua-enet plugin was not placed next to $exe" >&2
  exit 1
fi

# The LÖVR build does not produce a Vulkan driver. On macOS the client needs
# the Vulkan loader and MoltenVK at runtime, which come from the Vulkan SDK.
if [ "$target" = client ] && [ "$(uname -s)" = Darwin ] \
  && [ ! -e "$(dirname "$exe")/libvulkan.1.dylib" ] && [ -z "${VULKAN_SDK:-}" ]; then
  echo "note: no Vulkan loader found (libvulkan.1.dylib next to the executable, or VULKAN_SDK)." >&2
  echo "      Opening a window needs the Vulkan SDK (loader + MoltenVK): https://vulkan.lunarg.com" >&2
fi

echo "$exe"

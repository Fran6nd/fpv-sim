#!/usr/bin/env bash
# Builds a LÖVR engine binary from the vendored submodule at vendor/lovr.
#
# Usage: scripts/build-lovr.sh client|server
#
#   client  Full runtime: every LÖVR module, Vulkan renderer, audio, OpenXR,
#           with the goggles video encoder built in as a plugin.
#           Output: build/client/bin/lovr
#   server  Trimmed headless runtime: the graphics, audio and headset modules
#           are compiled out, together with the libraries only they use
#           (glslang, the Vulkan backend, Steam Audio, OpenXR).
#           Output: build/server/bin/lovr
#
# Both targets build two plugins and place them next to the executable, which
# is where LÖVR resolves `require`: lua-enet (`enet`, the netcode transport)
# and this repository's native/udp (`udp`, broadcast sockets for LAN
# discovery). The client also builds lovr-http (`http`, for the server list)
# and native/goggles_encoder (`goggles_encoder`, the H.264 video sender for the
# goggles link). The encoder reads the rendered picture, so it is client only:
# the server neither builds nor loads it.
#
# Environment:
#   BUILD_TYPE  CMake build type (default: Release)
#   JOBS        Parallel compile jobs (default: number of logical cores)
#   GENERATOR   CMake generator (default: Ninja when installed, else CMake's;
#               always CMake's own on Windows)
set -euo pipefail

usage() {
  echo "usage: $(basename "$0") client|server" >&2
  exit 2
}

[ "$#" -eq 1 ] || usage
target="$1"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# On Windows this runs in a POSIX-style shell (Git Bash) but CMake is a native
# program. The shell rewrites a lone path argument for it, yet leaves the
# `;`-separated plugin list alone, and CMake would then skip every plugin as a
# directory it cannot find. Hand CMake drive-letter paths throughout.
if command -v cygpath >/dev/null 2>&1; then
  repo_root="$(cygpath -m "$repo_root")"
fi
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

enet_plugin="$lovr_src/plugins/lua-enet"
http_plugin="$lovr_src/plugins/lovr-http"
udp_plugin="$repo_root/native/udp"
goggles_encoder_plugin="$repo_root/native/goggles_encoder"

case "$target" in
  client)
    # Stock configuration: all modules, every bundled plugin, plus ours.
    cmake_args+=("-DLOVR_PLUGINS=$enet_plugin;$http_plugin;$udp_plugin;$goggles_encoder_plugin")
    plugins=(enet http udp goggles_encoder)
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
      # The server needs the netcode and LAN discovery; skip the other plugins,
      # the goggles encoder among them.
      "-DLOVR_PLUGINS=$enet_plugin;$udp_plugin"
      # Works around a LÖVR source file that does not compile with graphics
      # off; see the comment in the included file.
      "-DCMAKE_PROJECT_lovr_INCLUDE=$repo_root/scripts/lovr-server-overrides.cmake"
    )
    # GLFW stays enabled on purpose: LÖVR's macOS platform layer
    # (src/core/os_macos.c) calls into it unconditionally, so the engine does
    # not link without it. The server never opens a window (conf.lua sets
    # t.window to nil), so GLFW is never initialised at runtime.
    plugins=(enet udp)
    ;;
  *)
    usage
    ;;
esac

# Configure and build output goes to stderr so stdout carries only the one
# line this script exists to print: the path to the engine binary. Callers
# capture it with $(build-lovr.sh ...).
cmake "${cmake_args[@]}" 1>&2
cmake --build "$build_dir" --config "$build_type" --parallel "$jobs" 1>&2

# macOS and Linux put the executable in bin/; on Windows it lands in the build
# directory itself, or in a per-configuration directory under it.
exe=""
for candidate in "$build_dir/bin/lovr" "$build_dir/lovr.exe" "$build_dir/$build_type/lovr.exe"; do
  if [ -x "$candidate" ]; then
    exe="$candidate"
    break
  fi
done
if [ -z "$exe" ]; then
  echo "build finished but no lovr executable was found under $build_dir" >&2
  exit 1
fi

# LÖVR loads plugins from the executable's directory; fail here rather than at
# the first `require` if one did not land there.
for plugin in "${plugins[@]}"; do
  if ! ls "$(dirname "$exe")/$plugin".* >/dev/null 2>&1; then
    echo "the '$plugin' plugin was not placed next to $exe" >&2
    exit 1
  fi
done

# The LÖVR build does not produce a Vulkan driver. On macOS the client loads
# MoltenVK from its own directory, unless a Vulkan SDK is installed.
if [ "$target" = client ] && [ "$(uname -s)" = Darwin ] && [ -z "${VULKAN_SDK:-}" ]; then
  bash "$repo_root/scripts/fetch-moltenvk.sh" "$(dirname "$exe")"
fi

echo "$exe"

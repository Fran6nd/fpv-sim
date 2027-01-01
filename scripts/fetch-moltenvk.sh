#!/usr/bin/env bash
# Put MoltenVK, the Vulkan driver for macOS, next to a LÖVR executable.
#
# Usage: scripts/fetch-moltenvk.sh DIRECTORY
#
# LÖVR renders through Vulkan and its build does not produce a driver. On macOS
# it falls back to loading libMoltenVK.dylib from the executable's directory,
# so placing the library there is all a client build needs. The official
# release is downloaded once into build/cache/, checked against a pinned
# SHA-256, and the library copied out of it.
set -euo pipefail

VERSION="v1.4.2"
ARCHIVE="MoltenVK-macos.tar"
SHA256="f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e"
URL="https://github.com/KhronosGroup/MoltenVK/releases/download/$VERSION/$ARCHIVE"
LIBRARY="MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib"
LICENSE="MoltenVK/LICENSE"

[ "$#" -eq 1 ] || { echo "usage: $(basename "$0") DIRECTORY" >&2; exit 2; }
destination="$1"
[ -d "$destination" ] || { echo "fetch-moltenvk: no such directory: $destination" >&2; exit 1; }

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cache="$root/build/cache/moltenvk-$VERSION"
archive="$cache/$ARCHIVE"
mkdir -p "$cache"

checksum_ok() {
  [ -f "$archive" ] && [ "$(shasum -a 256 "$archive" | cut -d ' ' -f 1)" = "$SHA256" ]
}

if ! checksum_ok; then
  echo "fetch-moltenvk: downloading MoltenVK $VERSION" >&2
  curl --fail --location --silent --show-error --output "$archive" "$URL"
  if ! checksum_ok; then
    rm -f "$archive"
    echo "fetch-moltenvk: checksum mismatch for $URL; nothing was installed" >&2
    exit 1
  fi
fi

tar -xf "$archive" -C "$cache" "$LIBRARY" "$LICENSE"
cp "$cache/$LIBRARY" "$destination/libMoltenVK.dylib"
cp "$cache/$LICENSE" "$destination/MoltenVK-LICENSE.txt"
echo "fetch-moltenvk: installed MoltenVK $VERSION in $destination" >&2

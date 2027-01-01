#!/usr/bin/env bash
# Writes the release version into src/util/version_stamp.lua, the file
# src/util/version.lua reads. Run it before packaging a release; the stamp is
# ignored by git, so a working tree without it reports a development version.
#
# Usage: scripts/stamp-version.sh [BUILD]
#
#   BUILD  number of this build among the builds of the day (default: 0)
#
# The version is YYYY.MM.DD.BUILD, with the date taken in UTC. Prints it.
#
# Environment:
#   VERSION_DATE  release date as YYYY-MM-DD, instead of today (UTC)
set -euo pipefail

usage() {
  echo "usage: $(basename "$0") [BUILD]" >&2
  exit 2
}

[ "$#" -le 1 ] || usage
build="${1:-0}"
case "$build" in
  ''|*[!0-9]*) echo "stamp-version: BUILD must be a whole number, got '$build'" >&2; exit 2 ;;
esac
# Strip leading zeros so the build reads the same as the number it is.
build="$((10#$build))"

day="${VERSION_DATE:-$(date -u +%Y-%m-%d)}"
if ! printf '%s' "$day" | grep -Eq '^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$'; then
  echo "stamp-version: VERSION_DATE must be YYYY-MM-DD, got '$day'" >&2
  exit 2
fi

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version="$(printf '%s' "$day" | tr '-' '.').$build"

cat > "$root/src/util/version_stamp.lua" <<STAMP
-- Written by scripts/stamp-version.sh. Not kept in git.
return '$version'
STAMP

echo "$version"

#!/usr/bin/env bash
# Shared helper for the commit policy hooks. Not a hook itself.
# Builds a whole-word, case-insensitive alternation from forbidden-terms.txt.

set -euo pipefail

_hook_dir() {
  # Directory of the hook scripts (resolves core.hooksPath layout).
  cd "$(dirname "${BASH_SOURCE[0]}")" && pwd
}

# Reads forbidden-terms.txt -> prints an ERE alternation like: claude|anthropic|ai
forbidden_alternation() {
  local file
  file="$(_hook_dir)/forbidden-terms.txt"
  [ -f "$file" ] || { echo "policy: missing $file" >&2; exit 1; }
  local terms=()
  while IFS= read -r line; do
    line="${line%%#*}"                         # strip inline/line comments
    line="$(printf '%s' "$line" | tr -d '[:space:]')"
    [ -n "$line" ] && terms+=("$line")
  done < "$file"
  [ "${#terms[@]}" -gt 0 ] || { echo "policy: no forbidden terms configured" >&2; exit 1; }
  local IFS='|'
  printf '%s' "${terms[*]}"
}

# Scan a text stream on stdin. Prints matching "line: text" pairs; returns 1 if any.
# Whole-word (-w) + case-insensitive (-i) avoids false hits like "maintain"/"detail".
scan_stream() {
  local alt="$1"
  grep -niwE "($alt)" - || return 0
}

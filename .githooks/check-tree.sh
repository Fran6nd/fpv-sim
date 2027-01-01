#!/usr/bin/env bash
# Scan every tracked file for what the commit hooks reject: forbidden
# references and placeholder markers. The hooks check each commit as it is
# made; this checks the whole tree, for CI.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

# shellcheck source=_forbidden_lib.sh
. "$root/.githooks/_forbidden_lib.sh"

alt="$(forbidden_alternation)"
fail=0

# Governance files may name the policy; vendored code is not ours to police.
while IFS= read -r -d '' file; do
  refs="$(grep -InwiE "($alt)" -- "$file" || true)"
  if [ -n "$refs" ]; then
    echo "policy: forbidden reference(s) in $file:" >&2
    printf '  %s\n' "$refs" >&2
    fail=1
  fi
  markers="$(grep -InwE '(TODO|FIXME|XXX|HACK|WIP)' -- "$file" || true)"
  if [ -n "$markers" ]; then
    echo "policy: placeholder marker(s) in $file:" >&2
    printf '  %s\n' "$markers" >&2
    fail=1
  fi
done < <(git ls-files -z -- . ':(exclude)CLAUDE.md' ':(exclude).githooks/**' ':(exclude)vendor/**')

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "policy: clean"

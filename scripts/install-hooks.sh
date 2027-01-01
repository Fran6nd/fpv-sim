#!/usr/bin/env bash
# Install the repository git hooks. Run once per clone.
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
cd "$root"

chmod +x .githooks/pre-commit .githooks/commit-msg .githooks/_forbidden_lib.sh
git config core.hooksPath .githooks

echo "Hooks installed: core.hooksPath -> .githooks"
echo "Active hooks: pre-commit, commit-msg"

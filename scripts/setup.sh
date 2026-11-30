#!/bin/sh
# Prepares a fresh clone: turns on the repository's git hooks and checks the toolchain.
set -eu

cd "$(dirname "$0")/.."
git config core.hooksPath .githooks
git config blame.ignoreRevsFile .git-blame-ignore-revs
echo "Hooks on: .githooks (pre-commit, commit-msg, pre-push)."
CHECK_RANGE= scripts/check.sh lint

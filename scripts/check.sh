#!/usr/bin/env bash
# Full verification: formatting, lint, type check, place build and the
# automated test suites. Run from anywhere: scripts/check.sh [suite ...]
#
# Needs the toolchain from rokit.toml (rokit install). The Roblox type
# definitions for luau-lsp are downloaded once into build/ (git-ignored).
set -euo pipefail

cd "$(dirname "$0")/.."

DEFS_URL="https://raw.githubusercontent.com/JohnnyMorganz/luau-lsp/main/scripts/globalTypes.None.d.luau"
DEFS="build/globalTypes.None.d.luau"

step() { printf '\n== %s\n' "$1"; }

step "Formatting (StyLua)"
stylua --check src tests

step "Lint (Selene)"
selene src tests

step "Type check (luau-lsp)"
mkdir -p build
if [ ! -s "$DEFS" ]; then
	curl -sSfL -o "$DEFS" "$DEFS_URL"
fi
rojo sourcemap -o sourcemap.json
# luau-lsp prints its own log lines in [brackets] and one line per type
# error or lint finding; any finding fails the check.
problems=$(luau-lsp analyze --definitions="$DEFS" --sourcemap=sourcemap.json src 2>&1 | grep -v '^\[' || true)
if [ -n "$problems" ]; then
	echo "$problems"
	exit 1
fi
echo "no type errors"

step "Build (Rojo)"
rojo build -o build/test.rbxl

step "Tests (Lune)"
lune run tests/run.luau "$@"

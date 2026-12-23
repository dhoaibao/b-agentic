#!/usr/bin/env sh
# Fail unless the bun on PATH is at least the packageManager pin in package.json. The pin also fixes
# the formatter, linter and type checker, which are built into Bun.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
required=$(sed -n 's/.*"packageManager": *"bun@\([0-9][0-9.]*\)".*/\1/p' "$root/package.json")
if [ -z "$required" ]; then
  echo "error: package.json has no packageManager bun pin" >&2
  exit 1
fi
if ! command -v bun >/dev/null 2>&1; then
  echo "error: Bun $required or newer is required; install Bun and retry" >&2
  exit 1
fi
found=$(bun --version)
if ! printf '%s\n%s\n' "$required" "$found" | sort -V -C; then
  echo "error: Bun $required or newer is required, found $found; run 'bun upgrade' and retry" >&2
  exit 1
fi

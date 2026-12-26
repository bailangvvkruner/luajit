#!/bin/sh
# Run all v3 syntax tests with JIT enabled and disabled.
set -eu
cd "$(dirname "$0")/../.."
bin=${LUAJIT:-./src/luajit}
for f in test/v3/*.lua; do
  echo "== $f (JIT)"
  timeout 60 "$bin" "$f"
  echo "== $f (-joff)"
  timeout 60 "$bin" -joff "$f"
done

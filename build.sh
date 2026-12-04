#!/usr/bin/env bash
# Shortcut: ./build.sh [example] [-release] builds tools/tk and forwards to tk build.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
formula --collection gt=src --out build build tools/tk/build.fm
exec ./build/tk build "$@"

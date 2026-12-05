#!/usr/bin/env bash
# Shortcut: ./build.sh [example] [-debug] is tk build (tools/tk). Every other command: ./build/tk <command>.
cd "$(dirname "$0")" && mkdir -p build && formula build --emit-obj --collection trame=src --collection vendor=vendor tools/tk -o build/tk.o && cc -no-pie build/tk.o -lm -ldl -lpthread -o build/tk && rm -f build/tk.o && exec ./build/tk build "$@"

#!/usr/bin/env bash
# Shortcut: ./build.sh [example] [-debug] is trame build (tools/trame). Every other command: ./build/trame <command>.
cd "$(dirname "$0")" && mkdir -p build && formula build --emit-obj --collection trame=src --collection vendor=vendor tools/trame -o build/trame.o && cc -no-pie build/trame.o -lm -ldl -lpthread -o build/trame && rm -f build/trame.o && exec ./build/trame build "$@"

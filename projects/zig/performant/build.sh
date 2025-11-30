#!/bin/bash
set -e
cd "$(dirname "$0")"
zig build-exe main.zig -O ReleaseFast -femit-bin=1brc
echo "Built: 1brc"

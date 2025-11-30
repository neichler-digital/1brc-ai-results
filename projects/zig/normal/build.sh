#!/bin/bash
set -e

cd "$(dirname "$0")"

# Build in release mode for performance
zig build-exe main.zig -O ReleaseFast -femit-bin=1brc

echo "Built: 1brc"

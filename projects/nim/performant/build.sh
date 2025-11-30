#!/bin/bash

# Build script for performant 1BRC solution in Nim

set -e

cd "$(dirname "$0")"

echo "Building performant 1BRC solution..."

# Maximum optimization flags:
# -d:release - Enable release mode
# -d:danger - Disable all runtime checks for maximum speed
# --opt:speed - Optimize for speed
# --passC:-march=native - Use native CPU instructions
# --passC:-flto - Link-time optimization
# --passL:-flto - Link-time optimization for linker
# --threads:on - Enable threading support
# --mm:arc - Use ARC memory management (faster than refc)

nim c \
    -d:release \
    -d:danger \
    --opt:speed \
    --passC:-march=native \
    --passC:-O3 \
    --passC:-flto \
    --passL:-flto \
    --threads:on \
    --mm:arc \
    -o:main \
    main.nim

echo "Build complete: ./main"
echo "Usage: ./main [input_file]"

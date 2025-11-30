#!/bin/bash
# Build script for performance-aware 1brc solution
# Compiler flags for maximum performance

nim compile \
  -d:danger \
  -d:release \
  --opt:speed \
  --passC:"-O3" \
  --passC:"-march=native" \
  --passC:"-flto" \
  --passL:"-flto" \
  --mm:arc \
  --threads:on \
  --out:main \
  main.nim

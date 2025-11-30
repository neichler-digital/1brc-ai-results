#!/bin/bash
# Build script for normal Rust solution
cd "$(dirname "$0")"
rustc -O main.rs -o main

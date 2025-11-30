#!/bin/bash
# Build script for OCaml 1BRC normal solution

set -e

cd "$(dirname "$0")"

echo "Compiling main.ml with ocamlopt..."
ocamlopt -O3 -o main str.cmxa main.ml

echo "Build complete: ./main"

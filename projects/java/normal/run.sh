#!/bin/bash
# Build and run the 1BRC normal solution

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# Compile
javac CalculateAverage.java

# Run with the provided file or default to sample.txt
INPUT_FILE="${1:-../../sample.txt}"
java CalculateAverage "$INPUT_FILE"

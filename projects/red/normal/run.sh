#!/bin/bash
# Run the 1BRC Red solution
# Usage: ./run.sh [input_file]
#   Default input file: ../../sample.txt

INPUT_FILE="${1:-../../sample.txt}"
red 1brc.red "$INPUT_FILE"

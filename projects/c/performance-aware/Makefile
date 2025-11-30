# Performance-Aware 1BRC Solution Makefile
#
# Compiler flags designed for maximum performance:
# - O3: Highest optimization level
# - march=native: Use all CPU instructions available
# - mavx2: Ensure AVX2 SIMD is available
# - flto: Link-time optimization for cross-module inlining
# - funroll-loops: Loop unrolling for IPC
# - ffast-math: Faster math (safe for our integer-focused code)
# - pthread: Threading support

CC = gcc
CFLAGS = -O3 -march=native -mavx2 -flto -funroll-loops -std=c11 -Wall -Wextra
LDFLAGS = -pthread -flto

TARGET = main
SOURCES = main.c

.PHONY: all clean run test

all: $(TARGET)

$(TARGET): $(SOURCES)
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

clean:
	rm -f $(TARGET)

# Run with test sample
test: $(TARGET)
	./$(TARGET) ../test_sample.txt

# Run with full sample
run: $(TARGET)
	time ./$(TARGET) ../../../sample.txt

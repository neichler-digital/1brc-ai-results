.PHONY: all clean run test

# Compiler flags for maximum performance
# -O3: Aggressive optimization
# -unsafe: Skip bounds checks (we use unsafe_get anyway)
# -nodynlink: No dynamic linking overhead
OCAMLOPT = ocamlopt
OCAMLFLAGS = -O3 -unsafe -nodynlink -inline 100 -I +unix
CC = gcc
CFLAGS = -O3 -Wall -I$(shell ocamlopt -where)

all: main

mmap_stubs.o: mmap_stubs.c
	$(CC) $(CFLAGS) -c mmap_stubs.c -o mmap_stubs.o

main: main.ml mmap_stubs.o
	$(OCAMLOPT) $(OCAMLFLAGS) -o main unix.cmxa mmap_stubs.o main.ml

clean:
	rm -f main *.cmi *.cmx *.o

test: main
	./main ../test_sample.txt

run: main
	./main ../../sample.txt

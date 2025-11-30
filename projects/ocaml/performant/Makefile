.PHONY: all clean run test

OCAMLOPT = ocamlopt
OCAMLFLAGS = -O3 -unsafe -inline 100

all: main

main: main.ml
	$(OCAMLOPT) $(OCAMLFLAGS) -I +unix unix.cmxa -o main main.ml

clean:
	rm -f main *.cmi *.cmx *.o

test: main
	./main ../test_sample.txt

run: main
	time ./main ../../../sample.txt

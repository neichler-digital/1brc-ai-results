CC = gcc
CFLAGS = -O3 -march=native -flto -fomit-frame-pointer -std=c11 -Wall -Wextra
LDFLAGS = -lpthread -flto

TARGET = main
SRC = main.c

.PHONY: all clean run test

all: $(TARGET)

$(TARGET): $(SRC)
	$(CC) $(CFLAGS) -o $(TARGET) $(SRC) $(LDFLAGS)

clean:
	rm -f $(TARGET)

run: $(TARGET)
	./$(TARGET) ../../sample.txt

test: $(TARGET)
	./$(TARGET) ../test_sample.txt

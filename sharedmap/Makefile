SHELL = /bin/sh
.SUFFIXES:
.SUFFIXES: .c .o

CC = gcc
EXE = sharedmap
LIB = -L../lib -l:libshr.a -lrt -lpthread -latomic

# Architecture detection
UNAME_M := $(shell uname -m)

all: all64

rh7: CFLAGS = -I../include -g3 -O0 -std=gnu99 -Wall -o $(EXE)
rh7: main

all64: CFLAGS = -I../include -g3 -O0 -std=gnu11 -pedantic -Wall -o $(EXE)
all64: main

debug: CFLAGS = -I../include -g3 -O0 -std=gnu11 -pedantic -Wall -o $(EXE)
debug: main

%: %.c
	@$(CC) $< $(CFLAGS) $(LIB)

clean:
	@if test -f $(EXE); then \
		rm ./$(EXE); \
	fi

install:
	@cp $(EXE) /usr/bin/.

.PHONY: all all64 debug clean install

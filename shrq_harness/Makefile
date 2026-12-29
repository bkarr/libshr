SHELL = /bin/sh
.SUFFIXES:
.SUFFIXES: .c .o

CC = gcc
EXE = shrq_harness
KILL = shrq_killtest
LIB = -L../lib -l:libshr.a -lrt -lpthread

# Architecture detection
UNAME_M := $(shell uname -m)

all: all64

rh7: CFLAGS = -I../include -g3 -O0 -std=gnu99 -Wall
rh7: main killtest

all64: CFLAGS = -I../include -static -g3 -O0 -std=gnu11 -pedantic -Wall
all64: main killtest

main: main.c
	@$(CC) $< $(CFLAGS) -o $(EXE) $(LIB)

killtest: killtest.c
	@$(CC) $< $(CFLAGS) -Wl,--wrap=clock_gettime -o $(KILL) $(LIB)

clean:
	@rm -f $(EXE) $(KILL)

.PHONY: all all64 rh7 main killtest clean

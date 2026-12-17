SHELL = /bin/bash
.SUFFIXES:
.SECONDARY:

VPATH=..
CC = gcc
CFLAGS = -I../../include -I.. -g3 -fPIC -std=gnu11 -pedantic -Wall -O0

TESTINT = test_internal
TESTSHR = test_shared
TESTQ = test_shrq
TESTMAP = test_shrmap
TESTSL = test_shrsl
TESTS = $(TESTINT) $(TESTSHR) $(TESTQ) $(TESTMAP) $(TESTSL)
LIB = -lrt -lpthread -latomic

# ARCH_FLAGS passed from parent Makefile, or detect if run standalone
UNAME_M := $(shell uname -m)
ARCH_FLAGS ?= $(if $(filter x86_64,$(UNAME_M)),-mcx16,$(if $(filter aarch64,$(UNAME_M)),-march=armv8-a -moutline-atomics,))

check: checkshr64 checkint64 checkq64 checkmap64 checksl64


checkmap64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o ../shared.o ../shared_map.o -o $(TESTMAP)
checkmap64: clean test_shrmap
	./$(TESTMAP)
checksl64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o ../shared.o ../shared_skiplist.o -o $(TESTSL)
checksl64: clean test_shrsl
	./$(TESTSL)
checkq64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o ../shared.o ../shared_q.o -o $(TESTQ)
checkq64: clean test_shrq
	./$(TESTQ)
checkint64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o -o $(TESTINT)
checkint64: clean test_internal
	./$(TESTINT)
checkshr64: CFLAGS += $(ARCH_FLAGS) ../shared.o -o $(TESTSHR)
checkshr64: clean test_shared
	./$(TESTSHR)


%: %.c
	@$(CC) $< $(CFLAGS) $(LIB)

clean:
	@rm -f -- core core.* $(TESTS)

.PHONY: clean checkint64 checkshr64 checkq64 checkmap64 checksl64

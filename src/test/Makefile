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
LIB = -lrt -lpthread

# ARCH_FLAGS passed from parent Makefile, or detect if run standalone
UNAME_M := $(shell uname -m)
ARCH_FLAGS ?= $(if $(filter x86_64,$(UNAME_M)),-mcx16,$(if $(filter aarch64,$(UNAME_M)),-march=armv8-a -moutline-atomics,))

check: checkshr64 checkint64 checkq64 checkmap64 checksl64


checkmap64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o ../shared.o ../shared_map.o -o $(TESTMAP)
checkmap64: clean test_shrmap
	./$(TESTMAP)
checksl64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o ../shared.o ../shared_skiplist.o -Wl,--wrap=malloc -o $(TESTSL)
checksl64: clean test_shrsl
	./$(TESTSL)
checkq64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o ../shared.o ../shared_q.o -Wl,--wrap=malloc -o $(TESTQ)
checkq64: clean test_shrq
	./$(TESTQ)
checkint64: CFLAGS += $(ARCH_FLAGS) ../shared_int.o -Wl,--wrap=posix_fallocate -o $(TESTINT)
checkint64: clean test_internal
	./$(TESTINT)
checkshr64: CFLAGS += $(ARCH_FLAGS) ../shared.o -o $(TESTSHR)
checkshr64: clean test_shared
	./$(TESTSHR)

# The unit tests and the library built together with the address, leak and
# undefined behaviour sanitizers; any report is a failure
ASANFLAGS = -I../../include -I.. -g3 -std=gnu11 -pedantic -Wall -O0 \
	-fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=all
LIBSRC = ../shared.c ../shared_int.c ../shared_q.c ../shared_map.c ../shared_skiplist.c

checkasan:
	@for i in $(TESTS); \
	do \
		case $$i in \
		$(TESTSL)|$(TESTQ)) wrap=-Wl,--wrap=malloc ;; \
		$(TESTINT)) wrap=-Wl,--wrap=posix_fallocate ;; \
		*) wrap= ;; \
		esac; \
		$(CC) $(ASANFLAGS) $(ARCH_FLAGS) $$i.c $(LIBSRC) $$wrap $(LIB) -o $$i.asan.out || exit 1; \
		echo "./$$i.asan.out"; \
		./$$i.asan.out || exit 1; \
	done

%: %.c
	@$(CC) $< $(CFLAGS) $(LIB)

clean:
	@rm -f -- core core.* $(TESTS) $(TESTS:=.asan.out)

.PHONY: clean checkasan checkint64 checkshr64 checkq64 checkmap64 checksl64

SHELL = /bin/bash
.SUFFIXES:
.SECONDARY:

CC = gcc
CFLAGS = -I../include -g3 -fPIC -std=gnu11 -pedantic -Wall
OBJECTS = shared.o shared_q.o shared_map.o shared_skiplist.o shared_int.o
TESTDIRS = test
TESTINT = test_internal
TESTSHR = test_share
TESTQ = test_shrq
TESTMAP = test_shrmap
TESTSL = test_shrsl
TESTS = $(TESTINT) $(TESTSHR) $(TESTQ) $(TESTMAP) $(TESTSL)
LIB = -lrt -lpthread

# Architecture detection
UNAME_M := $(shell uname -m)

ifeq ($(UNAME_M),x86_64)
    # x86_64: -mcx16 enables CMPXCHG16B for 128-bit atomics
    ARCH_FLAGS = -mcx16
else ifeq ($(UNAME_M),aarch64)
    # ARM64: Select optimization level based on GRAVITON variable
    ifeq ($(GRAVITON),5)
        ARCH_FLAGS = -march=armv9.2-a+sve2+lse -mtune=neoverse-v2
    else ifeq ($(GRAVITON),4)
        ARCH_FLAGS = -mcpu=neoverse-v2
    else ifeq ($(GRAVITON),3)
        ARCH_FLAGS = -mcpu=neoverse-v1
    else ifeq ($(GRAVITON),2)
        ARCH_FLAGS = -mcpu=neoverse-n1
    else
        # Generic ARM64: -moutline-atomics provides runtime LSE detection
        ARCH_FLAGS = -march=armv8-a -moutline-atomics
    endif
else ifeq ($(UNAME_M),i686)
    ARCH_FLAGS = -m32
endif

all: all64

rh7: CFLAGS = -I../include -g3 -fPIC -std=gnu99 -Wall
rh7: all64

all64: CFLAGS += $(ARCH_FLAGS) -c -O3
all64: shared shared_int shared_q shared_map shared_skiplist

debug: debug64

debug64: CFLAGS += $(ARCH_FLAGS) -c -O0
debug64: shared shared_int shared_q shared_map shared_skiplist

check: all64
	@for i in $(TESTDIRS); \
	do \
		$(MAKE) -C $$i check || exit 1; \
	done

check64: CFLAGS += $(ARCH_FLAGS) -DTESTMAIN -O0
check64: clean shared64 checkq64
#check64: clean shared64 checkq64 checkmap64

shared64: CFLAGS += $(ARCH_FLAGS) -c -O0
shared64: shared shared_int

checkq64: CFLAGS += $(ARCH_FLAGS) -c -O0
checkq64: shared64 shared_q
	@cd test && $(MAKE) ARCH_FLAGS="$(ARCH_FLAGS)" checkq64

checkmap64: CFLAGS += $(ARCH_FLAGS) -c -O0
checkmap64: shared64 shared_map
	@cd test && $(MAKE) ARCH_FLAGS="$(ARCH_FLAGS)" checkmap64

checksl64: CFLAGS += $(ARCH_FLAGS) -c -O0
checksl64: shared64 shared_skiplist
	@cd test && $(MAKE) ARCH_FLAGS="$(ARCH_FLAGS)" checksl64
checkint64: shared64
	@cd test && $(MAKE) ARCH_FLAGS="$(ARCH_FLAGS)" checkint64

checkshr64: shared64
	@cd test && $(MAKE) ARCH_FLAGS="$(ARCH_FLAGS)" checkshr64

checkasan:
	@cd test && $(MAKE) ARCH_FLAGS="$(ARCH_FLAGS)" checkasan

%: %.c
	@$(CC) $< $(CFLAGS) $(LIB)

clean:
	@rm -f -- core core.* $(OBJECTS) $(TESTS)
	@for i in $(TESTDIRS); \
	do \
		$(MAKE) -C $$i clean || exit 1; \
	done

.PHONY: all all64 debug debug64 check check64 checkmap64 checkq64 checksl64
.PHONY: clean shared64 checkint64 checkshr64 checkasan

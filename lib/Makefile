SHELL = /bin/sh
.SUFFIXES:
.SUFFIXES: .c .o

OBJECTS = ../src/shared_q.o ../src/shared_map.o ../src/shared_skiplist.o ../src/shared.o ../src/shared_int.o
LIB = libshr.a
SHARED_LIB = libshr.so

# Libraries the shared library itself depends on. Recording them in libshr.so
# means a program or binding that links with -lshr gets them automatically:
# the 128-bit compare-and-swap may be a call into libatomic.
SHARED_DEPS = -latomic

# Architecture detection for conditional 32-bit flag
UNAME_M := $(shell uname -m)

all: all64

rh7: all64

all64: $(OBJECTS)
	@ar -r $(LIB) $(OBJECTS)
	@gcc -shared -o $(SHARED_LIB) $(OBJECTS) $(SHARED_DEPS)
	@chmod 0755 $(SHARED_LIB)

all32: $(OBJECTS)
	@ar -r $(LIB) $(OBJECTS)
ifeq ($(UNAME_M),x86_64)
	@gcc -m32 -shared -o $(SHARED_LIB) $(OBJECTS) $(SHARED_DEPS)
else
	@gcc -shared -o $(SHARED_LIB) $(OBJECTS) $(SHARED_DEPS)
endif
	@chmod 0755 $(SHARED_LIB)


clean:
	@if test -f $(LIB); then \
		rm ./$(LIB); \
		rm ./$(SHARED_LIB); \
	fi

install:
	@cp $(LIB) /usr/lib/.
	@cp $(SHARED_LIB) /usr/lib/.
	@ldconfig

.PHONY: all all64 all32 clean install

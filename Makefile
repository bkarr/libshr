SHELL = /bin/sh
.SUFFIXES:
.SUFFIXES: .c .o

SUBDIRS		= src lib shrq_harness shrmap_harness shrsl_harness sharedq sharedmap sharedsl examples
MKDIRS		= src lib shrq_harness shrmap_harness shrsl_harness sharedq sharedmap sharedsl
TESTDIRS	= src
INSTDIRS	= include lib sharedq sharedmap sharedsl
EXDIRS		= examples

all:
	@for i in $(MKDIRS); \
	do \
		$(MAKE) -C $$i || exit 1; \
	done

rh7:
	@for i in $(MKDIRS); \
	do \
		$(MAKE) -C $$i rh7 || exit 1; \
	done

all64:
	@for i in $(MKDIRS); \
	do \
		$(MAKE) -C $$i all64 || exit 1; \
	done

# ARM64/Graviton optimized builds
graviton2:
	@for i in $(MKDIRS); \
	do \
		$(MAKE) -C $$i GRAVITON=2 all64 || exit 1; \
	done

graviton3:
	@for i in $(MKDIRS); \
	do \
		$(MAKE) -C $$i GRAVITON=3 all64 || exit 1; \
	done

graviton4:
	@for i in $(MKDIRS); \
	do \
		$(MAKE) -C $$i GRAVITON=4 all64 || exit 1; \
	done

graviton5:
	@for i in $(MKDIRS); \
	do \
		$(MAKE) -C $$i GRAVITON=5 all64 || exit 1; \
	done

clean:
	@for i in $(SUBDIRS); \
	do \
		$(MAKE) -C $$i clean || exit 1; \
	done

check:
	@for i in $(TESTDIRS); \
	do \
		$(MAKE) -C $$i check || exit 1; \
	done

install:
		@for i in $(INSTDIRS); \
		do \
			$(MAKE) -C $$i install || exit 1; \
		done

examples:
	@for i in $(EXDIRS); \
	do \
		$(MAKE) -C $$i || exit 1; \
	done

.PHONY: all all64 clean check install examples
.PHONY: graviton2 graviton3 graviton4 graviton5

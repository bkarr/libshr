# libshr

Version: 0.21.1

Library of data structures that exist in POSIX shared memory to be used
for interprocess communications.

#### Features of shared_q relative to POSIX IPC queue
- Size of queued item not limited to a preset maximum
- Does not have message priority levels, would use multiple queues instead
- Total size of queue memory limited by system file size limit
- Number of items on queue configurable and maximum governed by semaphore count
maximum
- Number of queues limited only by number of open files per process
- Separate process listener for arrivals on empty queue versus other monitoring
events
- Separate process listener for remove calls blocking on an empty queue
- Blocked calls can use real time signal for demand calls to implement pull processing model
- Event for very initial add, as well as, an add to empty queue
- Event for queue removal producing an empty queue
- Configurable performance related events for monitoring
- Ability to clean items older than a specified time limit from front of queue
- Can return time stamp for the last time the queue empty if not currently empty
- Can return the time the oldest item was added and its unique id, without removing it, to measure its age and to tell a stalled queue (same id) from a busy one
- Can be configured to discard items that have exceeded time limit
- Implemented [CoDel and adaptive LIFO](http://queue.acm.org/detail.cfm?id=2839461) algorithms for smoothing traffic spikes
- Test name to verify that it is a valid queue
- Vector operations to add and remove multiple items in a single call
- Vectors can pass type information for respective data fields


#### Features of shared_map
- Lock-free associative map of key/value pairs shared between processes
- Keys and values of arbitrary size, with no preset maximum
- Values can be vectors of fields, each with its own type
- add (fails if the key exists), put (insert or replace), get, and remove
- update and delete that apply only if the caller's state token still matches,
for optimistic concurrency
- Read part of one field, or just the types and lengths of the fields, without
copying the whole value
- The index grows as the map fills; any process in a call helps the move
- Wait for changes without polling: `shr_map_wait` sleeps until the map's
count of changes moves, in any process, and `shr_map_mark` with
`shr_map_scan` lists exactly what was added or replaced since the last
round (removals wake the wait but are not listed)
- Scan the map, or the keys under a prefix, one entry per call with a cursor
(`shr_map_scan`); optionally only entries written after a given token, or
keys without values.  A key present for the whole scan is returned at least
once; one may be returned twice if the index grows meanwhile.  Keys come in
no useful order
- Optional memory limit: when it is reached the map evicts the entries written
longest ago, or, if created with `shr_map_create_mode` and `SM_FAIL_WHEN_FULL`,
refuses adds and puts with `SH_ERR_NOMEM` and leaves its entries alone.  A
fail-when-full map at its limit also refuses a put that replaces a value, since
the new value is written before the old one is freed; and because freed blocks
are never merged, one that has filled with small values may refuse a large one
- Every value returned is a copy in the caller's buffer, so a reader never
holds a reference into shared memory
- Open a map read-only (`shr_map_open_mode` with `SM_READ_ONLY`): calls on that
handle that would change the map fail with `SH_ERR_ACCESS`, while reads, scans
and change notification work as usual.  This is a guard against mistakes, not a
security boundary (see the known limits)
- Test name to verify that it is a valid map


#### Features of shared_skiplist
- Lock-free skiplist of key/value pairs shared between processes, kept in key
order: keys are byte strings compared as `memcmp` compares them, a shorter key
before a longer one that starts with it (store integers big-endian to order
them numerically)
- Keys and values of arbitrary size, with no preset maximum
- add (fails if the key exists), put (insert or replace, returning the value
replaced), get, and remove (returning the value removed)
- Walk the keys in order from any key, one per call (`shr_sl_next`), optionally
keys only.  Keys come back in increasing order; a key present for the whole
walk is returned, with a value it had during the walk
- Pop the smallest or the largest key (`shr_sl_pop`), for a priority queue
shared between processes
- Optional memory limit: when it is reached the skiplist evicts the smallest key
(`SL_EVICT_LOW`) or the largest (`SL_EVICT_HIGH`), refusing with
`SH_ERR_LIMIT` a key that would itself be evicted first, so a full skiplist
keeps the best keys; or refuses adds and puts with `SH_ERR_NOMEM`
(`SL_FAIL_WHEN_FULL`)
- Every value returned is a copy in the caller's buffer
- Open a skiplist read-only (`shr_sl_open_mode` with `SL_READ_ONLY`): add, put,
remove, pop and destroy then fail with `SH_ERR_ACCESS` on that handle.  As for
maps, a guard against mistakes, not a security boundary
- Test name to verify that it is a valid skiplist

The protocol was modelled in Quint before it was written and checked
exhaustively, under ARM's weak memory model too, with process crashes; see
`spec/README.md`.

#### Changes to shared_q since 0.17.3
- Runs on ARM64 as well as x86_64, with builds tuned for AWS Graviton 2 to 5;
one set of atomic primitives is used on both
- Fixed a lost wakeup when an item arrived as a remove was about to block
- Fixed a SIGBUS and two races when several threads sharing one handle grew
the queue at once
- Fixed removes that could report an empty queue, or miss an item, on
processors with weaker memory ordering than x86
- Fixed a crash in LIFO mode when the stack was emptied by another process
- Shared memory now grows by at least an eighth of its size at a time instead
of a few pages, which roughly doubled the harness rates below and removed a
steep slowdown in objects that grow to tens of megabytes
- A process killed in the middle of a call no longer leaves an item that no
remove can reach, a wrong count, or lost room, any of which could in time block
the queue for good. **This changes the memory layout of queues (version 4)**:
queues made by an earlier version are refused and must be created again, and
every program that uses a queue must be rebuilt
- Formal models of the queue, the memory allocator and memory growth, checked
with a model checker (see `spec/README.md`)

#### Working
- shared_q -- interprocess queueing of arbitrary sized data of any type,
still developing unit tests, and tuning and optimization will be ongoing
- shrq_harness -- multi-threaded test harness for performance/stress testing
shared_q
- sharedq -- command line utility for managing/testing queues
- shrmap_harness -- multi-threaded test harness for performance/stress testing
shared_map
- sharedmap -- command line utility for managing/testing maps
- sharedsl -- command line utility for managing/testing skiplists

#### Newly working
- shared_map -- associative map of key/value pairs of arbitrary data. Unit
tests and multi-threaded stress tests pass on x86_64. It has not yet been run
on ARM64, and its memory layout may still change
- shared_skiplist -- ordered map of key/value pairs of arbitrary data, also a
priority queue. Unit tests and multi-threaded stress tests (`shrsl_harness`)
pass on x86_64. It has not yet been run on ARM64, and its interface and memory
layout may still change

#### Threads and handles
A queue, map or skiplist handle (`shr_q_s *`, `shr_map_s *`, `shr_sl_s *`) may be used by any number
of threads at once, or each thread may open its own; both work the same way.
- Close or destroy a handle only after every other thread has finished with
it. Nothing counts the threads using a handle, so a call still running on it
uses freed memory.
- Buffers passed to a call (`void **buffer, size_t *buff_size`) belong to the
calling thread. Two threads must not share one.
- A handle unmaps the old mappings it made as the shared memory grew only when
a call on it ends with no other call in progress on that handle. A thread
blocked in `shr_q_remove_wait`, `shr_q_add_wait`, their timed forms, or
`shr_map_wait` counts as a call in progress, so while one waits, the handle
keeps every mapping made since the wait began. This uses address space only,
and they are released after it returns. A handle that is never idle keeps them
the same way. Threads with their own handles do not hold back each other's.
- The signals of `shr_q_listen`, `shr_q_monitor` and `shr_q_call` are sent to
the process, and the system delivers each one to any thread that does not
block it.

#### Creating and sharing objects
- A queue, map or skiplist gets its name only when it is complete, so an open
finds all of it or nothing (`SH_ERR_EXIST`), and of several processes creating
the same one, one succeeds. A process killed while creating one leaves the name
free and a file `/dev/shm/.shr_new_*`, which can be deleted
- Its file can be read and written by its owner only (mode 0600). To share it
between users, change the file's mode or group; they need both read and write

#### Known limits of shared_q
- If a process is killed in the middle of a call, an item it had already taken
is lost with it, as is the memory of at most one item, and an event it was about
to report may not be; the queue keeps working, with its count, order and room
intact. A call waiting on the queue may then take up to a second to notice
- A listener (`shr_q_listen`) is told whenever an empty queue gets an item, but
can also be told of an item that is gone when it looks
- If a process is killed after its item is on the queue but before it has sent
the `shr_q_listen` signal, nobody sends it: the listener is next told when the
queue has been emptied and gets another item. A listener that must not miss an
item should also look at the queue now and then. Blocking removes look again
every second by themselves
- In adaptive LIFO mode, adds made at the same moment can pass the maximum
depth by the number of processes or threads adding

#### Known limits of shared_map
- No zero copy access to values
- A map with a memory limit that has filled with small values cannot later
store much larger ones, because freed memory blocks are split but never merged
- If a process is killed in the middle of a call, memory of retired indexes is
no longer released, one slot of the index may be left unusable, and
`shr_map_count` may be wrong by one from then on; the map keeps working, and
every key in it is still found
- Read-only open is enforced by the library, not the system: the memory is
still mapped for writing, because every read updates a shared count of calls
in progress, and a process that can open the map at all can open it for
writing

#### Known limits of shared_skiplist
- No zero copy access to values, and no vector values or update and delete by
state token, as the map has
- Lock-free, not wait-free: a call restarts its search on any change it meets,
so under heavy contention on a few keys one call can take a long time
- Nodes are never returned to the memory allocator, only reused for new keys,
so memory given to a skiplist that held many keys stays with it
- As with the map, freed blocks are never merged
- With a memory limit, an add or put can still fail with `SH_ERR_NOMEM` when
eviction does not free a block of the right size in time; it evicts at most 8
keys for one call
- If a process is killed in the middle of a call, at most one key's memory is
lost; a key it was removing may stay in the list as removed until another add
or put of that key unlinks it; the skiplist keeps working

***

## Dependencies
- gcc or clang with the `__atomic` builtins, including a 128 bit compare and exchange (links with libatomic)
- x86_64 with the cmpxchg16b instruction, or ARM64
- POSIX shared memory, semaphores and real time signals
- Removed explicit dependency on little endian ordering, but big endian ordering untested.

## Build
    ~ $ git clone https://github.com/bkarr/libshr.git
    ~ $ cd libshr
    ~/libshr $ make all

On AWS Graviton, a build tuned for the processor generation:

    ~/libshr $ make graviton3

## Test
Unit test:

    ~/libshr $ make check

Performance/stress test:

    ~/libshr $ cd shrq_harness
    ~/libshr/shrq_harness $ ./shrq_harness 2 1 100000
    input SUM[0..100000]=5000050000 output=5000050000
    time:  0.0419
    ~/libshr/shrq_harness $ ./shrq_harness 2 1 1000000
    input SUM[0..1000000]=500000500000 output=500000500000
    time:  0.4191
    ~/libshr/shrq_harness $ ./shrq_harness 8 1 530000
    input SUM[0..2120000]=2247201060000 output=2247201060000
    time:  0.5659
    ~/libshr/shrq_harness $ ./shrq_harness 8 1 5300000
    input SUM[0..21200000]=224720010600000 output=224720010600000
    time:  5.9774

Currently on my laptop, an AMD Ryzen 7 8840U (4 cores, 8 threads) running Linux
under WSL2, with 4 writers and 4 readers the harness writes to and reads from
the queue at about 3.6 million items per second (three runs of the long test
above took 5.6 to 6.0 seconds for 21.2 million items).  A single writer and
reader pass about 2.4 million items per second.

The harness checks that the sum of the values read equals the sum of the values
written, and prints `FAILED` and exits non-zero if not.  With `-1` every thread
uses the one handle that created the queue instead of opening its own.  With
`-p` another thread reads the oldest item with `shr_q_head` throughout; every
item it saw must be one that was removed, with the same added time, and not
removed before the read began.

Stress test of shared_map:

    ~/libshr $ cd shrmap_harness
    ~/libshr/shrmap_harness $ ./shrmap_harness 8 2000 200000
    keys present=1421 count=1421 inserts-removes=1421 errors=0
    map size=1032192 bytes
    time:  0.2683
    rate:  5962725 calls per second
    PASSED
    ~/libshr/shrmap_harness $ ./shrmap_harness 8 20000 200000 4194304
    keys present=9800 count=9800 evicted=243926 out of memory=19724 errors=0
    map size=4194304 bytes
    time:  0.4684
    rate:  3415452 calls per second
    PASSED

The arguments are the number of threads, the number of distinct keys they share,
the calls each thread makes, and an optional memory limit in bytes.  Each thread
adds, replaces, removes and reads keys chosen at random (4 calls in 10 are
reads), and every value that comes back is checked against its key.  At the end
the keys still present are counted by reading each one, by the map's own count,
and by the inserts less the removes the threads saw succeed; all three must
agree.  With a memory limit the map evicts, so only the first two are compared,
unless `-f` (before the other arguments) makes it refuse instead of evicting.
With `-s` every tenth key is added first and never removed, and another thread
scans the map over and over while the others work; each scan must return
every one of those keys (unless the map evicts), and every value it returns is
checked.  With `-w` a thread follows the map with `shr_map_changes`,
`shr_map_mark`, `shr_map_scan` and `shr_map_wait`, and at the end must hold
the latest version of every key.  With `-1` every thread uses the one handle
that created the map instead of opening its own.

On the same laptop 8 threads make about 6 million calls per second on a map of
a few thousand keys, and 4 to 5 million while filling a map of 100,000 keys
(about 48 megabytes).

In the run with a memory limit, "out of memory" counts adds and puts that were
refused because eviction did not free a block of the right size in time.  It
varies from none to tens of thousands between runs of this workload, which
mixes value sizes from 16 to 512 bytes.

Stress test of shared_skiplist:

    ~/libshr $ cd shrsl_harness
    ~/libshr/shrsl_harness $ ./shrsl_harness 8 2000 200000
    keys present=1418 walked=1418 count=1418 inserts-removes=1418 errors=0
    skiplist size=1052672 bytes
    time:  0.4595
    rate:  3481321 calls per second
    PASSED

The arguments are those of `shrmap_harness`.  Keys are `key-` and 8 digits,
so most keys share their first 8 bytes and every comparison reads the key
itself.  At the end the keys present are counted by reading each one, by
walking the list in order (which must return them in increasing order), by
the skiplist's own count, and by inserts less removes.  `-1`, `-s` and `-f`
are as for the map; `-h` makes a limited skiplist evict its largest keys
rather than its smallest, and `-p` makes the threads also pop from either
end.  With a limit it also counts calls refused because the key would have
been evicted first, which is not a failure.

## Install
    ~/libshr $ sudo make install

Or take an archive from the [releases](https://github.com/bkarr/libshr/releases):
the headers, both libraries and the utilities, for x86_64 or aarch64, and for
glibc 2.35 or later (`gnu`) or musl.  See `docs/RELEASING.md`.

## Command line interface

    ~/libshr/sharedq $ ./sharedq help
    sharedq [modifiers] <cmd>

       cmds			 actions
      ------		----------
      add			add item to queue
      create		create queue
      destroy		destroy queue
      drain			drains items in queue
      help			print list of commands
      level			set event depth level
      limit			set limit for timelimit event
      list			list of queues
      monitor		monitors queue for events
      remove		remove item from queue
      listen		listen for add to empty queue
      call			call when there are removes on empty queue
      pull			demo of pull model based on call signal

       modifiers		 effects
      -----------		---------
      -b			blocks waiting for an item to arrive
      -h			prints help for the specified command
      -x			prints output as hex dump
      -v			prints output with headers

    ~/libshr/sharedq $ ./sharedq -h create
    sharedq create <name> [<maxdepth>]

      --creates a named queue in shared memory

      where:
      <name>		name of queue
      <maxdepth>	optional maximum depth, defaults to largest possible value

       modifiers		 effects
      -----------		---------
      -h			    prints help for the specified command
    ~/libshr/sharedq $ ./sharedq create testq
    ~/libshr/sharedq $ ./sharedq -v list

       queues 		 depth 		 size
      --------		-------		------
      testq        	      0		4096

    ~/libshr/sharedq $ ./sharedq add testq Makefile
    ~/libshr/sharedq $ ./sharedq -v list

        queues 		 depth 		 size
       --------		-------		------
       testq       	      1		4096

    ~/libshr/sharedq $ ./sharedq -x remove testq

        0  1  2  3  4  5  6  7  8  9  A  B  C  D  E  F
        -----------------------------------------------
    0000 53 48 45 4C 4C 20 3D 20 2F 62 69 6E 2F 73 68 0A    SHELL = /bin/sh.
    0010 2E 53 55 46 46 49 58 45 53 3A 0A 2E 53 55 46 46    .SUFFIXES:..SUFF
    0020 49 58 45 53 3A 20 2E 63 20 2E 6F 0A 0A 43 43 20    IXES: .c .o..CC
    0030 3D 20 67 63 63 0A 45 58 45 20 3D 20 73 68 61 72    = gcc.EXE = shar
    0040 65 64 71 0A 4C 49 42 20 3D 20 2D 4C 2E 2E 2F 6C    edq.LIB = -L../l
    0050 69 62 20 2D 6C 73 68 72 20 2D 6C 72 74 20 2D 6C    ib -lshr -lrt -l
    0060 70 74 68 72 65 61 64 0A 0A 43 46 4C 41 47 53 20    pthread..CFLAGS
    0070 3D 20 2D 49 2E 2E 2F 69 6E 63 6C 75 64 65 20 2D    = -I../include -
    0080 67 33 20 2D 4F 30 20 2D 73 74 64 3D 67 6E 75 31    g3 -O0 -std=gnu1
    0090 31 20 2D 70 65 64 61 6E 74 69 63 20 2D 57 61 6C    1 -pedantic -Wal
    00A0 6C 20 2D 6F 20 24 28 45 58 45 29 0A 0A 61 6C 6C    l -o $(EXE)..all
    00B0 3A 20 6D 61 69 6E 0A 0A 25 3A 20 25 2E 63 0A 09    : main..%: %.c..
    00C0 40 24 28 43 43 29 20 24 3C 20 24 28 43 46 4C 41    @$(CC) $< $(CFLA
    00D0 47 53 29 20 24 28 4C 49 42 29 0A 0A 63 6C 65 61    GS) $(LIB)..clea
    00E0 6E 3A 0A 09 40 69 66 20 74 65 73 74 20 2D 66 20    n:..@if test -f
    00F0 24 28 45 58 45 29 3B 20 74 68 65 6E 20 5C 0A 09    $(EXE); then \..
        0  1  2  3  4  5  6  7  8  9  A  B  C  D  E  F
        -----------------------------------------------
    0100 09 72 6D 20 2E 2F 24 28 45 58 45 29 3B 20 5C 0A    .rm ./$(EXE); \.
    0110 09 66 69 0A 0A 69 6E 73 74 61 6C 6C 3A 0A 09 40    .fi..install:..@
    0120 63 70 20 24 28 45 58 45 29 20 2F 75 73 72 2F 62    cp $(EXE) /usr/b
    0130 69 6E 2F 2E 0A 0A 2E 50 48 4F 4E 59 3A 20 61 6C    in/....PHONY: al
    0140 6C 20 63 6C 65 61 6E 20 69 6E 73 74 61 6C 6C 0A    l clean install.


## Command line interface for maps

    ~/libshr/sharedmap $ ./sharedmap help
    sharedmap [modifiers] <cmd>

       cmds			 actions
      ------		----------
      add			add key and value, fails if key exists
      attr			print types and lengths of the fields of a value
      create		create map
      delete		remove key if value is unchanged since token
      destroy		destroy map
      get			print value of key
      help			print list of commands
      list			list of maps
      load			put a key and value for each line of input
      put			add key and value, or replace value of key
      remove		remove key and print its value
      select		print part of one field of a value
      update		replace value if unchanged since token

       modifiers		 effects
      -----------		---------
      -h			prints help for the specified command
      -x			prints output as hex dump
      -v			prints output with headers

    ~/libshr/sharedmap $ ./sharedmap create testmap
    ~/libshr/sharedmap $ ./sharedmap add testmap color green
    ~/libshr/sharedmap $ ./sharedmap -v get testmap color
    token:  1
    type:   object
    length: 5
    green
    ~/libshr/sharedmap $ ./sharedmap -v update testmap color blue 1
    token:  2
    ~/libshr/sharedmap $ ./sharedmap update testmap color pink 1
    sharedmap:  key exists or token does not match, current value follows
    token:  2
    type:   object
    length: 4
    blue
    ~/libshr/sharedmap $ ./sharedmap put testmap makefile Makefile
    ~/libshr/sharedmap $ ./sharedmap select testmap makefile 0 8 7
    /bin/sh
    ~/libshr/sharedmap $ ./sharedmap -v list

    	  maps  		  count 		   size
    	--------		---------		----------
    	testmap         	        2		      4096

    ~/libshr/sharedmap $ ./sharedmap remove testmap color
    blue
    ~/libshr/sharedmap $ ./sharedmap destroy testmap

A value that names a file stores the contents of the file.  The token printed
with -v identifies one stored value; update and delete take it and act only if
the value has not been replaced since.

## Command line interface for skiplists

    ~/libshr/sharedsl $ ./sharedsl help
    sharedsl [modifiers] <cmd>

       cmds			 actions
      ------		----------
      add			add key and value, fails if key exists
      create		create skiplist
      destroy		destroy skiplist
      dump			print keys and values in key order, or those in a range
      get			print value of key
      help			print list of commands
      list			list of skiplists
      load			put a key and value for each line of input
      next			print the first key after a key, and its value
      pop			remove and print the smallest or largest key
      put			add key and value, or replace value of key
      remove		remove key and print its value

       modifiers		 effects
      -----------		---------
      -h			prints help for the specified command
      -x			prints output as hex dump
      -v			prints output with headers

    ~/libshr/sharedsl $ ./sharedsl create scores
    ~/libshr/sharedsl $ ./sharedsl add scores carol 71
    ~/libshr/sharedsl $ ./sharedsl add scores alice 93
    ~/libshr/sharedsl $ ./sharedsl add scores bob 85
    ~/libshr/sharedsl $ ./sharedsl -v put scores bob 88
    token:  8
    length: 2
    85
    ~/libshr/sharedsl $ ./sharedsl get scores bob
    88
    ~/libshr/sharedsl $ ./sharedsl dump scores
    alice	93
    bob	88
    carol	71
    ~/libshr/sharedsl $ ./sharedsl dump scores b c
    bob	88
    ~/libshr/sharedsl $ ./sharedsl next scores alice
    bob	88
    ~/libshr/sharedsl $ ./sharedsl pop scores high
    carol	71
    ~/libshr/sharedsl $ ./sharedsl -v list

    	 skiplists 		  count 		   size 	 when full
    	-----------		---------		----------	-----------
    	scores          	        2		      4096	 evict low

    ~/libshr/sharedsl $ ./sharedsl remove scores bob
    88
    ~/libshr/sharedsl $ ./sharedsl destroy scores

A value that names a file stores the contents of the file.  `create` takes an
optional memory limit and then `low`, `high` or `fail`: evict the smallest key
(the default), evict the largest, or refuse.  `dump` prints keys in order, from
`<from>` and up to `<to>` if they are given, in the format `load` reads; `-k`
prints keys only.  `next` prints the first key after a key (`-i` includes the
key itself), and `pop` removes the `low` or `high` end.  With `-v`, `put`
prints the value it replaced.

## Using shared_map

    #include <shared_map.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>

    int main( void ) {

        shr_map_s *map = NULL;
        void *buffer = NULL;        // allocated and grown by the library
        size_t size = 0;

        // 0 means no memory limit; a limit makes the map evict when full
        if ( shr_map_create( &map, "example", 0 ) != SH_OK ) {
            return 1;
        }

        char *key = "color";
        char *value = "green";
        sm_item_s item = shr_map_put( map, (uint8_t*) key, strlen( key ),
                                      value, strlen( value ), &buffer, &size );

        item = shr_map_get( map, (uint8_t*) key, strlen( key ), &buffer, &size );
        if ( item.status == SH_OK ) {
            printf( "%.*s\n", (int) item.vlength, (char*) item.value );
        }

        // replace only if nobody has changed it since the get
        value = "blue";
        item = shr_map_update( map, (uint8_t*) key, strlen( key ), value,
                               strlen( value ), &buffer, &size, item.token );
        if ( item.status == SH_ERR_CONFLICT ) {
            // another process got there first; item.value is what it wrote
        }

        item = shr_map_remove( map, (uint8_t*) key, strlen( key ), &buffer, &size );

        free( buffer );
        shr_map_destroy( &map );    // or shr_map_close to leave it for others
        return 0;
    }

Another process attaches to the same map with `shr_map_open( &map, "example" )`.

## Using shared_skiplist

    #include <shared_skiplist.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>

    int main( void ) {

        shr_sl_s *sl = NULL;
        void *buffer = NULL;        // allocated and grown by the library
        size_t size = 0;

        // 0 means no memory limit; with one, SL_EVICT_LOW drops the smallest key
        if ( shr_sl_create( &sl, "example", 0, SL_FAIL_WHEN_FULL ) != SH_OK ) {
            return 1;
        }

        char *keys[] = { "pear", "apple", "fig" };
        for ( int i = 0; i < 3; i++ ) {
            shr_sl_add( sl, (uint8_t*) keys[ i ], strlen( keys[ i ] ), &i, sizeof(i) );
        }

        // in key order: apple, fig, pear
        sl_item_s item = shr_sl_next( sl, NULL, 0, 0, &buffer, &size );
        while ( item.status == SH_OK ) {
            printf( "%.*s=%d\n", (int) item.klength, (char*) item.key, *(int*) item.value );
            item = shr_sl_next( sl, item.key, item.klength, 0, &buffer, &size );
        }

        // take the largest
        item = shr_sl_pop( sl, SL_HIGH, &buffer, &size );
        if ( item.status == SH_OK ) {
            printf( "popped %.*s\n", (int) item.klength, (char*) item.key );
        }

        free( buffer );
        shr_sl_destroy( &sl );      // or shr_sl_close to leave it for others
        return 0;
    }

It prints `apple=1`, `fig=2`, `pear=0` and `popped pear`.  Another process
attaches with `shr_sl_open( &sl, "example" )`.

## Examples
For right now, unit tests, the multi-threaded test harnesses, and the command line
utilities all provide working examples of how to use the library.

There are also examples in C++ in the examples subdirectory: a connector that
passes items from one queue to another, and a splitter that copies each item to
two queues.  To build them enter 'make examples' on the command line in the
libshr directory.

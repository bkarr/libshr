# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

libshr is a C library implementing lock-free data structures in POSIX shared memory for high-performance interprocess communication (IPC). The primary component is `shared_q`, an inter-process queue supporting arbitrary-sized data with lock-free operations using atomic primitives (CAS, DWCAS).

Version: 0.21.10 (also in `VERSION`, which builds of dependent projects read; keep it, README.md and this line in step)
License: MIT

The second component is `shared_map`, a lock-free associative map of key/value pairs in shared memory. It is part of `lib/libshr.a` and `lib/libshr.so`, with its header `include/shared_map.h` installed alongside the queue's. Its concurrency protocol was modelled in Quint before it was written (see `spec/`).

The third is `shared_skiplist`, a lock-free skiplist of key/value pairs kept in key order, which is also a priority queue (pop either end). It is in the same libraries, with its header `include/shared_skiplist.h`. It implements the protocol checked in `spec/shared_skiplist*.qnt`.

## Build Commands

```bash
# Build everything (default 64-bit optimized build)
make all

# Run unit tests
make check

# Build and install library and utilities
sudo make install

# Build examples (C++)
make examples

# Clean build artifacts
make clean
```

### Build Variants

- `make all64` - 64-bit optimized build (same as `make all`); architecture flags are chosen from `uname -m`
- `make rh7` - RedHat 7 compatible build (uses gnu99 instead of gnu11)
- `make graviton2` / `graviton3` / `graviton4` / `graviton5` - ARM64 builds tuned for that Graviton generation
- `cd src && make debug` (or `debug64`) - compile the objects without optimization; there is no top-level debug target

There are no separate 32-bit targets; `src/Makefile` adds `-m32` only when the host itself is i686.

The build system creates:
- `lib/libshr.a` - static library
- `lib/libshr.so` - shared library
- `sharedq/sharedq` - command-line queue management utility
- `shrq_harness/shrq_harness` - multi-threaded performance/stress test harness for the queue
- `shrq_harness/shrq_killtest` - kills processes in the middle of queue calls and checks what they leave
- `sharedmap/sharedmap` - command-line map utility (create, with `-f` for fail-when-full; destroy, list, add, put, get, remove, update, delete, attr, select, load, dump, whose output `load` reads back, and watch, which prints changes as they happen)
- `shrmap_harness/shrmap_harness` - multi-threaded stress test harness for the map
- `sharedsl/sharedsl` - command-line skiplist utility (create, with an optional limit and `low`, `high` or `fail`; destroy, list, add, put, get, remove, next, pop, load, and dump in key order over an optional range, whose output `load` reads back)
- `shrsl_harness/shrsl_harness` - multi-threaded stress test harness for the skiplist

## Testing

### Unit Tests
```bash
make check

# Run specific test suites (from src/ directory)
cd src && make checkq64      # Queue tests only
cd src && make checkint64    # Internal memory tests only
cd src && make checkshr64    # Shared memory tests only
cd src && make checkmap64    # Map tests only
cd src && make checksl64     # Skiplist tests only
cd src && make checkasan     # All of them under the address, leak and undefined behaviour sanitizers
```
Tests are located in `src/test/`:
- `test_internal.c` - Tests internal memory allocation functions, and that failed creates, opens and destroys release all they hold (descriptors are counted; memory is only seen by `checkasan`). A test must release its own handles and buffers, or `checkasan` fails
- `test_shared.c` - Tests base shared memory operations
- `test_shrq.c` - Tests shared queue operations
- `test_shrmap.c` - Tests shared map operations (single-threaded; its last test creates a map with a 4096 byte limit and depends on exactly 20 entries fitting, so it is sensitive to the size of the map header)
- `test_shrsl.c` - Tests skiplist operations (single-threaded: order, short and long keys, walks, pops, fail-when-full, eviction at both ends and admission)

### Performance/Stress Testing
```bash
cd shrq_harness
./shrq_harness [-1] [-l | -p] <ncpus> <threads_per_cpu> <iterations> [<size>]

# Example: 8 cpus x 4 threads = 32 threads, half writers, half readers
./shrq_harness 8 4 530000
```
`<ncpus>` may not exceed the CPUs online, and the total thread count must be even. The harness validates correct ordering by summing integer values, prints `FAILED` and exits non-zero if the sums differ, and reports throughput. With `-1` every thread uses the creating handle instead of opening its own. With `-p` (`./shrq_harness -p 4 2 200000`) a peeker thread calls `shr_q_head` throughout; every id it saw must be of an item removed, with the same added time, and not one whose removal was counted before the peek began. It prints the number of peeks and errors and `FAILED` on any error. Without the re-read of `HEAD_CNT` and `HEAD` it fails in every run. With `-l` (`./shrq_harness -l 4 1 100000`) the queue is in adaptive LIFO mode, every thread adds one item, and then all remove until it is empty, round after round. A plain load of `STACK_HEAD` in `deq` makes it hang in nearly every run on ARM (GCC 13 at `-O3`), also under `qemu-aarch64`, but not on x86_64.

```bash
cd shrq_harness
./shrq_killtest [<random kills>]          # default 10000
```
Kills a process after every single instruction of an add, a remove (both also in LIFO mode) and an add that raises an event, by single-stepping it with `ptrace`, and checks the queue each time; does the same, every 13th instruction, to a process creating a queue, map or skiplist, which must then be absent or work; stops an add just after it linked its item and, after every 3rd instruction of a remove, has another process move `TAIL` on, where the remove must not say "empty" (fails in 0.21.4); after every 3rd instruction of a `shr_q_head` in LIFO mode has another process add to the queue and then take the only item off the stack, where it must not say "empty" (fails in 0.21.5); after every 3rd instruction of a `shr_q_event` stops another just after it cleared the node of the only event, where the first must not abort (fails in 0.21.10); then kills adding and removing processes at random, most of them asleep, and checks that items keep moving, none is delivered twice, no more are missing than readers were killed, and the queue ends empty with all its room. Prints `PASSED` or `FAILED`. It fails in every part against 0.20.1. Where atomics are load/store-exclusive loops a call cannot be stepped, and that part is reported as left out. It is linked with `--wrap=clock_gettime` and reads the clock with a system call: the vdso starts again when the clock ticks, and on a busy machine a stepped call never got out of it.

```bash
cd shrmap_harness
./shrmap_harness <threads> <keys> <iterations_per_thread> [<max_size>]

./shrmap_harness 8 2000 200000            # unlimited map
./shrmap_harness 8 20000 200000 4194304   # 4 MB limit, exercises eviction
./shrmap_harness -f 8 20000 200000 4194304   # 4 MB limit, refuses when full
./shrmap_harness -s 8 20000 200000        # plus a thread that scans repeatedly
./shrmap_harness -w 8 2000 200000         # plus a thread that follows changes
./shrmap_harness -1 -s -w 8 20000 200000  # every thread on one shared handle
```
Threads share one key set and add, put, remove and get at random. Values are derived from their key, so every value returned is checked; at the end the keys present, `shr_map_count` and inserts less removes must agree (the last is skipped when a limit makes the map evict, but kept with `-f`, which creates the map with `SM_FAIL_WHEN_FULL`). It prints `PASSED` or `FAILED` and exits non-zero on failure. With a limit it also prints the number of calls refused with `SH_ERR_NOMEM`, which is not a failure. With `-s`, every tenth key is added first and never removed, and a scanner thread runs full scans until the workers finish; each scan must return all of those keys (not checked when the map evicts) and only valid values. With `-w`, a watcher thread runs the feed loop (changes, mark, scan after the last mark, wait); at the end it must hold the latest token of every key in the map. With `ID_CNTR` in place of the mark this fails in about 2 runs in 5.

```bash
cd shrsl_harness
./shrsl_harness 8 2000 200000             # unlimited skiplist
./shrsl_harness -p 8 2000 200000          # threads also pop either end
./shrsl_harness -s 8 20000 200000         # plus a thread that walks in order repeatedly
./shrsl_harness 8 20000 200000 1048576    # 1 MB limit, evicts the smallest keys
./shrsl_harness -h -p 8 20000 200000 1048576  # evicts the largest keys
./shrsl_harness -f 8 20000 200000 1048576 # refuses when full
./shrsl_harness -1 -s 8 20000 200000      # every thread on one shared handle
```
The same checks as the map harness, plus a walk in order with `shr_sl_next` that must agree with the gets and the count and return keys in increasing order. Keys are `key-%08ld`, so most share their 8 byte prefix and every comparison reads the pair (K1). A put counts as an insert when it returns no old value. With a limit, `SH_ERR_LIMIT` (admission, E3) is counted as refused, not a failure. With one rule removed at a time (scratch copies, not kept), it fails or hangs for V2, V3, S3's link re-read, S7, S1, S6 and K2; it does not catch S3's token re-read, K1 or S5, whose windows are a few instructions wide.

### Continuous Integration
`.github/workflows/ci.yml` runs on native x86_64 and ARM64 runners (`ubuntu-24.04`, `ubuntu-24.04-arm`, and `ubuntu-22.04-arm`, whose libatomic takes a lock): `make all`, `make check`, `make examples` and `ci/stress.sh`, which runs every harness configuration above and `shrq_killtest` `ROUNDS` times (the queue harness with `<ncpus>` capped at `nproc` and more threads per CPU, the same total) (default 3) and reports a run over `LIMIT` seconds (default 300) as `HUNG`. It also builds `graviton2`..`graviton5` on the ARM runner (testing all but `graviton5`, whose `-march=armv9.2-a` is newer than the runner's cores), `rh7`, and builds and tests under musl in Alpine on both architectures (with `docker run`, since JavaScript actions do not run in an Alpine container on ARM).

### Releases
`.github/workflows/release.yml`, described in `docs/RELEASING.md`: a pushed tag `v<version>` runs all of `ci.yml`, builds the archives and publishes a GitHub release. Its steps are scripts that also run locally: `ci/release-check.sh <tag>` (the tag, `VERSION`, README.md, this file and `CHANGELOG.md` agree), `ci/release-notes.sh <version>` (that version's section of `CHANGELOG.md`, the release text) and `ci/dist.sh` (builds, packs `dist/libshr-<version>-<arch>-linux-<gnu|musl>.tar.gz`, and tries the unpacked archive; also run by `ci.yml`). Record changes that users see under `## Unreleased` in `CHANGELOG.md`.

## Architecture

### Core Components

**shared_q** (`src/shared_q.c`, `include/shared_q.h`)
- Lock-free FIFO queue with configurable LIFO mode (adaptive LIFO/CoDel algorithms)
- Supports arbitrary-sized items, vector operations, type metadata
- Event notification system (queue empty, queue full, time limits, depth levels)
- Signal-based notifications for blocking operations (real-time signal support)
- `shr_q_head`: the added time and unique id of the oldest item, without removing it (age is `CLOCK_REALTIME` now less that time). The same id in two reads means nothing was removed from the front between them; ids are not consecutive, so they are not a count. In adaptive LIFO mode it reports the front of the item queue, or the top of the stack if every item is stacked. It reads the item's data slot header and is valid only if `HEAD_CNT` and `HEAD` (or `STACK_HD_CNT` and `STACK_HEAD`) are unchanged after an `ORDER_READS()` (`spec/queue_head_wm.qnt`). It says "empty" only if `confirmed_empty` agrees: the two lists are looked at one after the other (`spec/queue_head_empty_wm.qnt`)
- Implemented using lock-free linked list in shared memory with atomic operations

**shared_map** (`src/shared_map.c`, `include/shared_map.h`)
- Hash map with arbitrary-sized keys and values, vector values with per-field types, and an optional size limit with eviction, or with refusal (`shr_map_create_mode` with `SM_FAIL_WHEN_FULL`)
- Operations: `add` (fail if present), `put` (insert or replace), `update` / `delete` (conditional on a state token), `remove`, `get`, `scan` (one entry per call with a cursor, optionally by key prefix, by token, or keys only; returns the key in `item.key` / `item.klength`), `get_select` (part of one field), `get_attr` (field types and lengths), each with a vector form where it applies
- Every value returned is a copy in the caller's buffer; there is no zero-copy access (see below for why)
- Read-only handles: `shr_map_open_mode` with `SM_READ_ONLY` sets `read_only` in the handle, and add, addv, put, putv, update, updatev, remove, delete and destroy return `SH_ERR_ACCESS` on it, before any guard. Reads, scans, `changes`, `mark`, `wait` and `wake` (which changes no entry) are allowed. Advisory only: the memory stays mapped `PROT_WRITE`, since a get raises and lowers the calls-in-progress count, and a true `PROT_READ` handle would need another way to keep retired indexes from being freed under it
- Change notification: `shr_map_changes` (a count of changes), `shr_map_wait` (sleep until it differs, with an optional relative timeout), `shr_map_wake` (count a change without making one, to release waiters) and `shr_map_mark` (a token below every entry not yet published, the `after_token` for the next scan); the feed loop is documented above `shr_map_mark`. Always on: the harness showed no measurable cost
- All of the above are lock-free except `shr_map_wait`, which sleeps by design. A get writes to shared memory only to raise and lower the count of calls in progress (and, when that count shows it is alone, to free retired indexes and raise the token mark)

**shared memory management** (`src/shared_int.c`, `src/shared_int.h`)
- Memory-mapped file management (`/dev/shm/` on Linux)
- Lock-free memory allocation with bucket-based free lists
- Dynamic expansion without locks: `expand` grows the file with `posix_fallocate` (grow-only) and each handle maps a new extent. Growth is geometric, by at least 1/8 of the current size (`GROWTH_SHIFT`), cut back to the size limit if there is one, and falls back to just the pages needed (to hold the slots that are missing, not all that were asked for) if the larger size cannot be allocated. The file is grown before the size is put in `EXPAND_SIZE` (see `spec/extent.qnt`)
- Extent-based memory tracking (linked list of mmapped regions)

- Creating an object: `create_hidden_object` makes it under a name `.shr_new_*`, the type formats it, and `publish_object` writes the tag and gives it its name with `link()`. Nothing may be initialised after `publish_object`. Files are mode 0600 (`FILE_MODE`)

**shared_skiplist** (`src/shared_skiplist.c`, `include/shared_skiplist.h`)
- Ordered map: keys are byte strings, ordered by `memcmp`, a shorter key before a longer one it starts; values are copied to the caller's buffer
- Operations: `add` (`SH_ERR_CONFLICT` if present), `put` (returns the value replaced, `value` NULL if inserted), `get`, `remove` (returns the value), `next` (the first key after or at a key, optionally keys only), `pop` (smallest or largest), `count`
- Size limit with `SL_EVICT_LOW` / `SL_EVICT_HIGH` (evict that end; a key worse than the end is refused with `SH_ERR_LIMIT`) or `SL_FAIL_WHEN_FULL` (`SH_ERR_NOMEM`)
- Read-only handles as for the map: `shr_sl_open_mode` with `SL_READ_ONLY`; add, put, remove, pop and destroy return `SH_ERR_ACCESS`. Advisory only
- All lock-free; no notification, vectors or tokens-conditional updates yet

**shared utilities** (`src/shared.c`, `include/shared.h`)
- Status codes and type enumerations
- Time manipulation macros (`timespecadd`, `timespecsub`, `timespeccmp`)

### Key Data Structures

**Queue Layout** (in shared memory array):
- Header slots: event queues, item queue head/tail, semaphores, timestamps, notification PIDs/signals
- Lock-free linked list of nodes, each node contains: next pointer, generation counter, event type, data slot reference
- Data slots: variable-size allocation with header (timestamp, unique ID, type, vector count, length)

**Map Layout** (layout version 4):
- Header slots after `BASE`: current index, previous index (differs from current only while growing), hash seed (low 32 bits; bit 32 is the fail-when-full flag, set at create and never changed), list of retired indexes, count of calls in progress, eviction scan hand, growth retry mark, slots held by live pairs, change count (its first 4 bytes are a futex word: count << 1, bit 0 set while a waiter is asleep), token mark. The base slots `BUFFER` and `FREE_HEAD`..`FREE_TL_CNT` are used by maps too (buffer size, the index pool), so they are not spare
- An index is a descriptor (bucket count, next index, segment size, segment slots) and one or more segments of buckets. It is normally one block, with the descriptor in the spare slots of its first bucket; a map at its size limit may build it from smaller free blocks
- A bucket is 64 slots: bucket word (bitmap of slots in use plus frozen/done flags, version counter) and 20 two-word entries
- An entry is (low: pair slot, size class, 14-bit hash tag, frozen/dead flags; high: token). Tokens come from `ID_CNTR` and are never reused
- A pair is one allocated block: header (allocated size, token, hash, type and vector count, value length, key length), key, value. Pairs are immutable once published

**Map Protocol** (rules R1-R6 and E1-E3 in `spec/shared_map.qnt`, repeated above the private functions in `shared_map.c`):
- Publish a slot only by a DWCAS on the bucket word; the entry word decides an entry's value and its death (replace is one DWCAS; remove marks dead, clears the bit, empties the slot)
- Readers copy, then validate that the entry word is unchanged; a key *mismatch* is also trusted only if the entry word is unchanged. Pairs are freed immediately, with no reader counts. This is why a pointer into a pair cannot be handed to a caller
- A hit or a miss is acted on only after re-reading the bucket word
- Scan (rules S1-S3): the cursor is a bucket position in reverse-bit order with the slot in its low 5 bits, so it stays valid as the index doubles (bucket b splits into adjacent positions b and b+n, and an entry keeps its slot number). Each entry is validated like a get, filtered by token from the entry word alone (tokens are never reused), and returned only after the bucket word is re-read. Each call is a short guarded call; nothing is held between calls. A key present throughout is returned at least once; duplicates are possible across growth or a remove and re-add
- An emptied slot keeps the token of the entry it had, `(0, token)`, and a claim swaps from the word it read. Only a slot never used is `(0, 0)`, and a helper of a growth copies only into such a one (R5e): otherwise a late helper brings back an entry that was removed
- Growth doubles the index: freeze the old bucket word, freeze each entry, copy old slot i to slot i of its destination bucket, mark the bucket done. Any thread may help, and an operation that sees growth first migrates the old bucket for its key
- Retired indexes go on a deferred list and are freed when a call that is ending finds itself the only call in progress. A process that dies inside a call leaves that count raised, and retired indexes are then never freed
- Notification (`spec/map_notify_wm.qnt`): every change bumps the change count after its DWCAS has taken effect (in `map_store` after a publish or a replace, and in `retire_entry` for remove, delete and both evictions), and makes the futex wake call only if a waiter set the asleep bit. A waiter sets the bit with a CAS and sleeps on that exact value, so a change between its check and its sleep cannot be lost; while asleep it holds the handle's extent count but not the map-wide count of calls in progress. A writer draws its token before it publishes, so `ID_CNTR` is not a safe `after_token`: the call that ends alone reads `ID_CNTR` before its `AFS` and raises the token mark to it. The mark lags under constant overlapping calls or after a process dies inside a call; scans then return more, never less
- Eviction (size-limited maps only): scan buckets from a shared hand, prefer entries of the request's size class or the two above, evict the lowest token (least recently written) of a small sample, and give its block straight to the evicting thread. A full bucket that cannot grow evicts its own lowest token. A map without a limit, or one created with `SM_FAIL_WHEN_FULL`, returns `SH_ERR_NOMEM` instead (the model's `EVICT = false`); a fail-when-full map grows its index whenever a bucket is full, without the `growth_pays` test
- Pairs and index segments come from `alloc_exact_data`, which splits a larger free block and returns the remainder to the free lists. Blocks are never merged, so a limited map that has filled with small values cannot later store large ones

**Skiplist Layout** (layout version 1, `SLVERSION`):
- Header slots after `BASE`: head tower, mode (`sl_full_e`), then one free list head (top, counter) per tower height 1..`MAXH` (16)
- A node: free list next and counter (the allocator words, never read by a search), token, height (fixed for the life of the block), count of shares, key prefix (first 8 bytes big-endian, zero padded, so prefixes order as keys do), value word (pair | dead flag, token), then one link per level (successor | mark, stamp). Nodes are allocated with `alloc_exact_data` and never returned to it; a freed node goes on the free list for its height (type-stable). The head is a node of `MAXH` levels with token fixed and never freed
- A pair: allocated size, value length, key length, spare, key, value. Freed with its node (K2), or by the put that replaced it
- Heights are 1 + ctz(hash)/2 (probability 1/4 per level), hashed from `ID_CNTR` and the pair slot

**Skiplist Protocol** (rules S1-S7, K1-K2, V1-V4, E1-E3, R1 in `spec/shared_skiplist.qnt`, repeated above the private functions in `shared_skiplist.c`):
- Every link write takes a new stamp from `ID_CNTR`; every link CAS expects an unmarked word. Remove sets the dead flag in the value word (the removal), marks levels top down, full fence, then a cleanup search that seeks the node (`target.tgt`); the inserter links level 0, then upper levels, full fence, then a cleanup search if its level 0 is marked. Count 2: whoever releases last frees node and pair
- `walk` re-reads pred's link and token after reading curr (token, prefix or K1 key, link), and restarts from the head on any difference or on a marked pred link; it unlinks marked nodes it passes
- Reuse (`init_node`) is a run of `ASTORE`s: token, prefix, value word high then low, count, each link high then low. Every load of skiplist state is an `ALOAD`; copies are bracketed by `ORDER_READS()`
- Eviction is a pop of the evicted end (`take_end`); the evicting thread keeps the node its release freed (any height) and reuses the victim's pair block if large enough, up to `EVICT_TRIES` (8) evictions per call. The cleanup search takes the key where it is, in the victim's pair, which the remover's share keeps until that search returns: it must be a search for that key (one past the end goes by links to the node), and must need no `malloc`
- `next` restarts from the head for the same target (R1); a dead node is passed by continuing along level 0 from it

**Threads and handles**:
- A handle may be shared by any number of threads (README "Threads and handles"). Its only mutable fields are `current`, `prev`, `accessors` and `releasing`; everything else is set at open. `spec/extent_wm.qnt` models threads sharing a handle
- Every read through `->current`, even of one header word, must be inside a guard (`guard_q_memory`, `guard_map_memory`, `guard_sl_memory`, or the map's handle-only `hold_extents` / `drop_extents`): another thread on the same handle can grow the object and unmap the extent just read from `current` when it finds no other call on the handle. The map's empty-map checks and `shr_map_changes` / `mark` / `wake` once read it unguarded
- Close and destroy must come after every other thread has finished with the handle; nothing counts them
- Blocked calls (`shr_q_*_wait`, `shr_map_wait`) keep the handle's `accessors` raised, so the handle releases no old extents until they return
- All three harnesses take `-1` (one shared handle); a missing guard on a single load is too narrow for them to hit

**Memory Model**:
- Lock-free operations use CAS (Compare-And-Swap) and DWCAS (Double-Word CAS)
- ABA problem prevention via generation counters in DWCAS operations
- Separate head/tail pointers spread across cache lines
- Node numbers from `ID_CNTR` start at 1 (`init_data_allocator`): 0 is what a cleared node holds, and `add_end` / `fifo_add` store a node's slot before its number
- Moving a tail on (`add_end`, `help_tail`) reads the slot after it and then its number, each with `ALOAD`: a plain 16 byte load is two loads on ARM before ARMv8.4 (`spec/node_lists_wm.qnt`)
- Queue layout version 4 (`QVERSION`): item nodes carry sequence numbers and the header's `COUNT` is not used by queues

**Queue: killed processes** (rules C1-C5 in `spec/queue_crash.qnt`, repeated above `help_tail` in `shared_q.c`; under ARM weak memory `spec/queue_crash_wm.qnt`):
- Only the list says what is on the queue: depth is the last node's sequence number less `HEAD_CNT` (`queue_depth`), so never add a counter that is changed in a step of its own
- The semaphores only wake sleepers. A call takes a token, if there is one, *before* it looks at the list and looks whether it got one or not; taking it after a success loses wake-ups (`new_token_late`)
- `TAIL` may be left one node behind, and may move at any moment: anything that finds `HEAD` equal to `TAIL` says "empty" only if `list_is_empty` agrees, which looks behind `HEAD`'s own node and re-reads `HEAD_CNT`
- `PRODS` only goes up. A remove that waits compares it with what it was when the call began, read before it raises `CALL_BLOCKS` (`spec/queue_prod.qnt`, rules P1-P3)
- Whether the queue was empty before an add (arrival signal, `SQ_EVNT_NONEMPTY`) is decided by the items ahead of its own, never by the depth: `spec/queue_signal.qnt`, rules N1-N3 above `lifo_add`
- Every sleep goes through `sleep_on`, which wakes each `RECHECK_SEC` to look again

**Atomic Primitives** (defined in `src/shared_int.h`):
- `CAS(mem, old, new)` - compare-and-swap
- `DWCAS(mem, old, new)` - double-word compare-and-swap (128-bit, on x86_64 and ARM64)
- `AFA(mem, v)` - atomic fetch-and-add
- `AFS(mem, v)` - atomic fetch-and-sub
- `ALOAD(mem)` - ordered (acquire) load of one word; every load of shared map state uses it
- `ORDER_READS()` - makes later plain loads at least as new as earlier ones; brackets bulk reads such as `memcpy` of a pair
- The `__atomic_*` builtins with `__ATOMIC_ACQ_REL`, except `DWCAS` on x86_64 and ARM64: `__sync_val_compare_and_swap` (a full barrier), which GCC inlines as `lock cmpxchg16b`, or on ARM64 as `caspal` or an `ldxp`/`stlxp` loop (with `-moutline-atomics`, a call to libgcc's `__aarch64_cas16_sync`). GCC never inlines a 16 byte `__atomic` compare and exchange; it calls libatomic, which on x86_64 musl, and on ARM64 in GCC 12 and earlier (and in GCC 13 on a CPU without LSE2), takes a lock private to the process (not lock-free, not atomic between processes). Nothing links with libatomic, so such a call should fail to link. `nm src/*.o | grep atomic_compare_exchange_16` shows a build that still calls it

### Build System Structure

```
Makefile              # Top-level: iterates through subdirs
├── src/Makefile      # Compiles .c → .o files, runs tests
├── lib/Makefile      # Creates libshr.a and libshr.so from objects
├── sharedq/Makefile  # Builds queue CLI utility
├── sharedmap/Makefile  # Builds map CLI utility
├── sharedsl/Makefile   # Builds skiplist CLI utility
├── shrq_harness/Makefile  # Builds queue test harness
├── shrmap_harness/Makefile  # Builds map test harness
├── shrsl_harness/Makefile  # Builds skiplist test harness
└── examples/Makefile # Builds the C++ examples
```

Common flags: `-std=gnu11 -pedantic -Wall -fPIC`, plus architecture flags from `src/Makefile` (`-mcx16` on x86_64, `-march` / `-mcpu` on ARM64)

### Command-Line Interface

The `sharedq` utility provides queue operations from the shell:

```bash
./sharedq create <name> [<maxdepth>]  # Create queue
./sharedq add <qname> <data|file>     # Add item
./sharedq remove <qname>              # Remove item
./sharedq -b remove <qname>           # Blocking remove
./sharedq list                        # List queues
./sharedq -v list                     # Verbose listing
./sharedq -x remove <qname>           # Hex dump output
./sharedq destroy <qname>             # Destroy queue
./sharedq drain <qname>               # Drain all items from queue
./sharedq monitor <qname>             # Monitor events
./sharedq listen <qname>              # Listen for add to empty queue
./sharedq call <qname>                # Notify when removes block on empty queue
./sharedq level <qname> <depth>       # Set event depth level
./sharedq limit <qname> <seconds>     # Set time limit for timelimit event
./sharedq head <qname>                # Age and id of the oldest item, and the count
```

## Platform Dependencies

**Current platform support:**
- Requires the GCC/Clang `__atomic_*` builtins, and the 16 byte `__sync` compare-and-swap. Nothing links with `-latomic`: do not add it
- x86_64: needs the `cmpxchg16b` instruction (`-mcx16` flag), inlined by `DWCAS`
- ARM64: generic builds use `-march=armv8-a -moutline-atomics` (LSE detected at run time); the Graviton targets set `-mcpu` / `-march` for that core
- Uses POSIX shared memory (`/dev/shm/`), semaphores, real-time signals
- Originally developed for little-endian (big-endian untested)

**ARM/Graviton:**
The atomic primitives use `__ATOMIC_ACQ_REL` (acquire on failure), which is correct on ARM's relaxed memory model and costs nothing extra on x86. Plain loads that must not go backwards relative to an earlier load are ordered with `ORDER_READS()` or `ALOAD()`. `docs/ARM_GRAVITON_PORTING_GUIDE.md` and `docs/ARM64_PORTING_PLAN.md` give the analysis behind this, and `spec/weak_mem.qnt` and `spec/shared_map_wm.qnt` model the queue and the map under an ARM-like memory model. The map has so far been run only on x86_64.

## Formal Models

`spec/` holds Quint models, described in `spec/README.md` with their results: the queue (`shared_q.qnt`), the queue under ARM weak memory (`weak_mem.qnt`, with node reuse through the free list and the LIFO stack `queue_reuse_wm.qnt`, and what the tails of the node lists may name `node_lists_wm.qnt`, and reading the head item's time and id while removes reuse its data slot `queue_head_wm.qnt`, and when it may say that the queue is empty `queue_head_empty_wm.qnt`, and how a remove reads the size of an item that is still on its list `queue_reserve_wm.qnt`, and which add tells the listener `queue_signal.qnt`, under ARM weak memory `queue_signal_wm.qnt`, and a process killed inside a call `queue_crash.qnt`, under ARM weak memory `queue_crash_wm.qnt`, and which waiting removes `shr_q_prod` ends `queue_prod.qnt`), the bucket allocator (`data_alloc.qnt`), extent growth (`extent.qnt`, and under ARM weak memory `extent_wm.qnt`), the map protocol including growth and eviction (`shared_map.qnt`), the map under ARM weak memory (`shared_map_wm.qnt`, its deferred release of retired indexes in `map_defer_wm.qnt`, and change notification with the token mark in `map_notify_wm.qnt`), the splitting allocator (`split_alloc.qnt`, and under ARM weak memory `split_alloc_wm.qnt`) and the lock-free skiplist implemented in `src/shared_skiplist.c` (`shared_skiplist.qnt`, its configurations, rule-removed variants, eviction, range scans and node-pool free lists in `shared_skiplist_configs.qnt`, `shared_skiplist_configs2.qnt`, `shared_skiplist_variants.qnt`, `shared_skiplist_evict.qnt`, `shared_skiplist_scan.qnt` and `shared_skiplist_pool.qnt`, and under ARM weak memory `shared_skiplist_wm.qnt`, with its configurations in `shared_skiplist_wm_configs.qnt`, variants in `shared_skiplist_wm_variants.qnt` and `shared_skiplist_wm_put_variants.qnt`, and eviction and scans in `shared_skiplist_wm_evict.qnt`, `shared_skiplist_wm_evict_variants.qnt` and `shared_skiplist_wm_scan_variants.qnt`, crashes in `shared_skiplist_wm_crash.qnt` and node pools in `shared_skiplist_wm_pool.qnt`). Run with `quint run` (random simulation) or `quint verify --backend tlc` (exhaustive, with `--invariant safety`, or `--temporal progress` for lock-freedom in the skiplist models; only one at a time, they share a port). A TLC run that prints no state count checked nothing: Quint's translation fails silently once a file holds too many instances of a large model.

## Code Modification Guidelines

- **Retry loops:** a loop that reads shared memory again must do it with `ALOAD`, or pass a barrier on every way round. The compiler may otherwise keep the first value in a register (`deq` did on ARM); neither the models nor x86_64 show it.
- **Atomic operations:** All atomic primitives are centralized in `src/shared_int.h` via macros (CAS, DWCAS, AFA, AFS). Changes to memory ordering semantics should be made there.
- **Memory layout versions:** The queue header uses a VERSION field. Structural changes to shared memory layout require version increment and migration logic.
- **Lock-free invariants:** Modifications to queue operations must maintain lock-free progress guarantees and ABA counter semantics.
- **Queue protocol changes:** the same for `spec/queue_crash.qnt` and `spec/queue_crash_wm.qnt` (and `spec/queue_signal.qnt` and `spec/queue_signal_wm.qnt` for signals, `spec/node_lists_wm.qnt` for the node lists, `spec/queue_prod.qnt` for `shr_q_prod`, `spec/queue_head_empty_wm.qnt` for what `shr_q_head` finds empty, and `spec/queue_reserve_wm.qnt` for `reserve_buffer`), and run `shrq_killtest`.
- **Map protocol changes:** Change the model in `spec/shared_map.qnt` first and check it, including the rule-removed variants, before changing `shared_map.c`. The model only sees the interleavings its configurations allow (the key-mismatch rule R4b was missed until a configuration reused a freed pair for another key), so add a configuration for any new interleaving the code depends on.
- **Skiplist protocol changes:** the same, in `spec/shared_skiplist.qnt` and `spec/shared_skiplist_wm.qnt` and their configuration and variant files. Bump `SLVERSION` on any change to the header, node or pair layout. The model's read sites `link`, `node`, `valid`, `vword`, `copy` and `pkey` must stay ordered loads; the two full fences and the high-word-first release stores on reuse are required under ARM.
- **Map reads:** Any new read of shared map state must be an `ALOAD`, and anything read from a pair must be confirmed by re-reading the entry word before it is used as a length, returned, or treated as "not this key".
- **Map layout:** Bump `MPVERSION` on any change to the header, bucket, entry or index descriptor. There is no migration: older maps are rejected on open.
- **Slots and mappings:** A slot read from shared memory may lie beyond what this handle has mapped. Go through `insure_in_range` (or `reach`) before using it as an address, even if it is only to be freed; `free_data_slots` does so itself.
- **Keys in the buffer:** a caller may pass a key that lies in the buffer it passes too (`shr_sl_next` and `shr_map_scan` leave one there). A call that reads the key again after it has written to or replaced the buffer needs `key_apart_from_buffer`, or the key in the pair, as `remove_key` and `take_end` use it.
- **Removes from the queue:** whatever can fail for want of memory comes before the item is unlinked (`reserve_buffer`). What it reads of a block that is still on the list is used only if the head, looked at first, and then its counter have not changed.
- **Shared memory expansion:** The library supports dynamic growth via `resize_extent()` and `expand()`. New allocations must be lock-free compatible.

## Features of shared_q

- No preset maximum item size (unlike POSIX message queues)
- Configurable max queue depth (limited by semaphore count max)
- Separate event listeners for: initial add, add-to-empty, remove-from-full, queue empty, depth levels, time limits
- Blocked calls can use real-time signals for demand/pull processing
- Timestamp tracking and idle time checking, and the age and id of the oldest item (`shr_q_head`)
- Optional discard of expired items based on time limit
- CoDel and adaptive LIFO algorithms for traffic spike smoothing
- Vector operations (add/remove multiple items atomically) with type metadata
- Queue name validation to verify it's a valid queue object

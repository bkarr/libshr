# Quint model of shared_q

`shared_q.qnt` is a [Quint](https://quint-lang.org) model of the lock-free
paths in `src/shared_q.c` and `src/shared_int.c`: `shr_q_add_wait`,
`shr_q_remove_wait`, `add_end`, `remove_front`, the free node list, the
adaptive LIFO stack and the `ENQ_SEM` / `DEQ_SEM` gates.

Every read or write of shared memory is one atomic step, so the checker
explores every interleaving of those accesses.  Each step in the model
carries the C statement it stands for as a comment.

## Running

Needs `quint` (`npm i -g @informalsystems/quint`) and a JDK 17+ for the
model checkers.

```bash
# random simulation (fast, not exhaustive)
quint run shared_q.qnt --main fifo_2p2c --invariant fifoSafety \
    --max-steps 400 --max-samples 20000

# exhaustive, explicit-state check with TLC
quint verify shared_q.qnt --main fifo_small --backend tlc --invariant fifoSafety
quint verify shared_q.qnt --main lifo_small --backend tlc --invariant lifoSafety
```

## Configurations

| module        | producers x items | consumers | notes                              |
|---------------|-------------------|-----------|------------------------------------|
| `fifo_small`  | 2 x 1             | 2         | smallest concurrent instance       |
| `fifo_1p2c`   | 1 x 3             | 2         | node recycling through free list   |
| `fifo_depth2` | 3 x 1             | 1         | producers block on `ENQ_SEM`       |
| `fifo_nomem`  | 2 x 2             | 1         | pool of 3 nodes, adds fail NOMEM   |
| `fifo_2p2c`   | 2 x 2             | 2         | large; tens of millions of states  |
| `lifo_small`  | 2 x 1             | 2         | adaptive LIFO, `LEVEL = 1`         |
| `lifo_2p2c`   | 2 x 2             | 2         | adaptive LIFO, large               |

## Properties

| invariant         | meaning                                                          |
|-------------------|------------------------------------------------------------------|
| `noFault`         | no out-of-range slot dereference, no `assert()` would fire       |
| `listsWellFormed` | queue, free list and stack are proper chains; head never passes tail |
| `nodesExclusive`  | a node is in one list or owned by one process (no double alloc)  |
| `noDuplicates`    | no item removed twice                                            |
| `noLoss`          | at quiescence every added item has been removed                  |
| `fifoOrder`       | per-producer order is preserved (FIFO configurations)            |
| `noSpuriousEmpty` | a remove that passed `DEQ_SEM` never sees an empty queue         |
| `countersInRange` | `COUNT` and the semaphores stay within `0..MAXDEPTH`             |

`fifoSafety` and `lifoSafety` bundle these.

## Data slot allocator

`data_alloc.qnt` is a separate model of `alloc_data_slots`,
`find_first_fit`, `lookup_freed_data`, `alloc_new_data` and
`free_data_slots`: the per-size buckets of free blocks, each a counted stack
threaded through the first word of the free blocks.  The queue between the
allocating producer and the freeing consumer is abstracted to a set, so
blocks may be freed in any order.

```bash
quint verify data_alloc.qnt --main alloc_small --backend tlc --invariant safety
quint verify data_alloc.qnt --main alloc_2cls  --backend tlc --invariant safety
quint verify data_alloc.qnt --main alloc_aba   --backend tlc --invariant safety
```

| module        | allocators x ops | freers | classes | notes                             |
|---------------|------------------|--------|---------|-----------------------------------|
| `alloc_small` | 2 x 2            | 2      | 1       | smallest concurrent instance      |
| `alloc_3a1f`  | 3 x 1            | 1      | 1       |                                   |
| `alloc_1a2f`  | 1 x 4            | 2      | 1       | one allocator cycling blocks      |
| `alloc_aba`   | 2 x 3            | 1      | 1       | smallest instance allowing stack ABA |
| `alloc_2cls`  | 2 x 2            | 2      | 2       | small request served from larger bucket |
| `alloc_nomem` | 2 x 3            | 1      | 2       | one block, allocations fail NOMEM |
| `alloc_1cls`  | 2 x 3            | 2      | 1       | large; needs a long TLC run       |

| invariant          | meaning                                                      |
|--------------------|--------------------------------------------------------------|
| `noFault`          | no bad dereference; no block returned smaller than requested |
| `stacksWellFormed` | each bucket is a cycle-free chain of valid blocks            |
| `blocksExclusive`  | no double allocation, no double free                         |
| `noLeak`           | every carved block is free, in transit, or owned             |
| `sizePreserved`    | a block stays in the bucket for the size it was carved with  |
| `allReturned`      | at quiescence every block is back on a free stack            |

## Extent growth

`extent.qnt` models growth of the shared memory object: `expand`,
`resize_extent`, `insure_in_range`, `insure_fit`, `alloc_new_data` and
`release_prev_extents`.  It separates state shared through the file
(`SIZE`, `EXPAND_SIZE`, `DATA_ALLOC`, the file length) from state private
to a handle (`base->current`, `base->prev`, `base->accessors`, the extent
list), and lets several threads share one handle.

```bash
quint verify extent.qnt --main ext_2proc   --backend tlc --invariant safety
quint verify extent.qnt --main ext_2thread --backend tlc --invariant safety
quint verify extent.qnt --main ext_2thread_before --backend tlc --invariant noUseAfterFree
```

Avoid starting two `quint verify` runs at the same moment: they can collide
on a local port while starting up.

| module               | threads                                          | notes                    |
|----------------------|--------------------------------------------------|--------------------------|
| `ext_2proc`          | 2 writers, one handle each                       |                          |
| `ext_2thread`        | 2 writers sharing a handle                       |                          |
| `ext_writer_reader`  | 1 writer; 2 readers sharing a handle             |                          |
| `ext_nomem`          | file size limit reached                          |                          |
| `ext_shared_handle`  | 1 writer; a writer and a reader sharing a handle | large; bounded run only  |

The model found two defects, both needing threads that share a handle, and
both since fixed in `src/shared_int.c`:

- `release_prev_extents` could read `head->next` from an `extent_s` another
  thread had just freed (`noUseAfterFree`)
- `insure_in_range` could return an extent too short for the requested slot
  (`noOutOfRange`)

The constants `FIX_RELEASE` and `FIX_RANGE` switch each fix off again.  Each
`*_before` module is a configuration with both off, and reproduces the
defects.

| invariant          | meaning                                                         |
|--------------------|-----------------------------------------------------------------|
| `noUseAfterFree`   | `release_prev_extents` never reads a freed `extent_s`           |
| `noUnmappedAccess` | no access through an array pointer after its extent is unmapped |
| `noOutOfRange`     | every slot access lies inside the extent it goes through        |
| `noSigbus`         | no access to a mapped page beyond end of file                   |
| `sizesConsistent`  | `DATA_ALLOC <= SIZE <= EXPAND_SIZE` and `SIZE <=` file length   |
| `mappedWithinFile` | no extent is mapped longer than the file                        |
| `extentListOk`     | `prev` reaches `current` through mapped, growing extents        |
| `accessorsExact`   | `accessors` equals the threads inside a guarded call            |

## Not modelled

- the three models are checked separately, not composed: in `shared_q.qnt`
  an item is just its id, and `shared_q.qnt` and `data_alloc.qnt` assume a
  fixed-size array
- reuse of a freed `extent_s` address by `malloc` (extent ids are unique)
- events, signals, timestamps, CoDel / expiry discard, vectors
- weak memory ordering: steps are sequentially consistent
- liveness (lock-freedom); only safety invariants are checked

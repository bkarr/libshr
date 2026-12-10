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

## Weak memory (ARM)

`weak_mem.qnt` checks a reduced queue under an ARM-like weak memory model,
where a plain load may return an older value.  It is a view-based model in
the style of Promising-ARM without promises; the header comment describes
the rules.  The queue is reduced to `add_end`, `fifo_remove` /
`remove_front` and the `DEQ_SEM` gate, with a fresh node per item.

```bash
quint verify weak_mem.qnt --main wm_2e1d --backend tlc --invariant safety
quint verify weak_mem.qnt --main wm_1e2d --backend tlc --invariant safety
quint verify weak_mem.qnt --main wm_1e2d_before --backend tlc --invariant noSpuriousEmpty
```

`integrity` is everything except `noSpuriousEmpty`: no bad dereference,
well-formed list, no stale node contents returned, no duplicates, no loss,
per-enqueuer order.

| module    | enqueuers x items | dequeuers | `safety`    |
|-----------|-------------------|-----------|-------------|
| `wm_1e1d` | 1 x 2             | 1         | holds       |
| `wm_2e1d` | 2 x 1             | 1         | holds       |
| `wm_1e2d` | 1 x 2             | 2         | holds       |
| `wm_2e2d` | 2 x 1             | 2         | holds       |

The model found two ARM-only defects, both from comparing `HEAD` and `TAIL`
read by independent plain loads, and both since fixed.

**Empty when it is not.**  A dequeuer holding a `DEQ_SEM` token could read
the current `HEAD` and an older `TAIL`, see them equal, and return
`SH_ERR_EMPTY` while an item was queued (nothing was lost: the token was
posted back).  `confirmed_empty()` in `src/shared_q.c` now rechecks with
ordered reads.  It still reports empty when the queue really is empty with a
token held, which is what `shr_q_prod` relies on.  Switch: `FIX_EMPTY`.

**Not empty when it is.**  `remove_front` refuses to remove the node `TAIL`
points at.  With a `TAIL` older than the `HEAD` it was compared with, that
check could pass wrongly and the last node, or the node a lagging `TAIL`
still points at, was removed while still part of the list.  This needs a
remover that is allowed to try on an empty list: the free node list, which
has no semaphore, or the item queue once `shr_q_prod` has left an extra
token.  Two changes in `src/shared_int.c` and `next_item` close it, and
the model shows each is insufficient alone:

- `ORDER_READS()` before the `TAIL` read in `remove_front` (switch
  `FIX_TAIL`), so `TAIL` is at least as new as the `HEAD` that produced `ref`
- a node whose `next` points to itself is treated as the last node and not
  removed (switch `FIX_SELF`), because `next` can also be read stale

| module          | list       | setup                          | `integrity` |
|-----------------|------------|--------------------------------|-------------|
| `wm_prod`       | item queue | 1 item, 1 extra token          | holds       |
| `wm_prod2`      | item queue | 2 items, 1 extra token         | bounded     |
| `wm_free`       | free list  | 1 thread frees 2, 2 allocate   | holds       |
| `wm_free2`      | free list  | 2 threads free 1 each, 2 allocate | bounded   |

"bounded" means TLC found no violation but did not finish: `wm_prod2` was
stopped after 15 minutes (30M states, depth 42) and `wm_free2` after 25
minutes (49M states, depth 38).

`wm_prod_before` and `wm_free_before` (no fixes), `wm_free_selfonly` and
`wm_free_tailonly` (one fix each) all fail `integrity`; `wm_1e2d_before`
and `wm_2e2d_before` fail `noSpuriousEmpty`.

Two variants show what the result rests on:

- `*_nodep` drops the rule that a load is ordered after the load that
  produced its address.  `integrity` then fails: `add_end` reads the current
  `TAIL`, reads stale contents of the node it points to, and its helping
  `DWCAS` stores those into `TAIL`.  ARMv8 hardware provides this ordering;
  C does not promise it for these unsynchronised accesses.
- `*_relaxed` makes the atomics neither acquire nor release.  `integrity`
  still holds in this model, but that result is weak: the main job of a
  release store is to stop the thread's earlier plain stores from being
  delayed past it, and this model never delays stores.

Limits of this model: no promises (stores take effect in program order, no
load buffering), a failing CAS is assumed to read the latest value, no free
list or node reuse, no LIFO stack (so the `STACK_HEAD` read in
`confirmed_empty()` is not modelled), and it describes the hardware, not
what a compiler may do with racy plain accesses.

## Not modelled

- the three models are checked separately, not composed: in `shared_q.qnt`
  an item is just its id, and `shared_q.qnt` and `data_alloc.qnt` assume a
  fixed-size array
- reuse of a freed `extent_s` address by `malloc` (extent ids are unique)
- events, signals, timestamps, CoDel / expiry discard, vectors
- weak memory ordering, except in `weak_mem.qnt`: the other models are
  sequentially consistent
- liveness (lock-freedom); only safety invariants are checked

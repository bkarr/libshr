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

### Geometric growth

`expand` used to grow the file by only the pages a request needed, so an
object growing to tens of megabytes was extended and remapped thousands of
times.  It now grows by at least a fraction of the current size.  The model
was extended first, with constants for the policy:

| constant      | meaning                                                              |
|---------------|----------------------------------------------------------------------|
| `GROW_DIV`    | grow by the larger of the pages needed and size / `GROW_DIV`; 0 = off |
| `MAXSIZE`     | `array[ MAX_SIZE ]`, the size limit of the object; 0 = none          |
| `CLAMP`       | a step that would pass `MAXSIZE` is cut back to it                   |
| `FALLBACK`    | if `posix_fallocate` fails, retry with just the pages needed         |
| `ALLOC_FIRST` | grow the file before the size is put in `EXPAND_SIZE`                |
| `NEEDS`       | pages needed per expansion, per writer                               |

Two more invariants, checked together with the others as `growthSafety`:

| invariant      | meaning                                                             |
|----------------|---------------------------------------------------------------------|
| `noEarlyNomem` | `SH_ERR_NOMEM` only when the pages needed no longer fit             |
| `expandBacked` | `EXPAND_SIZE` is not left ahead of the file once no call is between setting it and growing the file |

```bash
quint verify extent.qnt --main geo_limit --backend tlc --invariant growthSafety
quint verify extent.qnt --main geo_no_clamp --backend tlc --invariant noEarlyNomem
```

The `geo_*` modules have all four parts switched on, which is what
`src/shared_int.c` now does (with size / 8 where the model uses size / 2, so
that a step exceeds one page at model sizes).  All pass `growthSafety`:

| module              | setup                                                        | states |
|---------------------|--------------------------------------------------------------|--------|
| `geo_2proc`         | 2 writers, one handle each, no limit reached                 | 93k    |
| `geo_2thread`       | 2 writers sharing a handle                                   | 499k   |
| `geo_writer_reader` | 1 writer; 2 readers sharing a handle                         | 390k   |
| `geo_limit`         | size limit that a geometric step would pass                  | 202k   |
| `geo_limit_reader`  | the same, with a reader sharing a handle with a writer       | 16.5M  |
| `geo_file`          | `posix_fallocate` refuses the geometric step, not the pages needed | 217k |
| `geo_file_thread`   | the same with 2 writers sharing a handle                     | 1.9M   |
| `geo_needs`         | writers needing 1 and 2 pages, file limit reached            | 109k   |

`geo_limit` and `geo_file` also pass `expandWithinFile` (`EXPAND_SIZE` never
exceeds the file length at all), and fail the witness `neverAtLimit`, so the
limit is reached.

Variants with a part left out:

| module                   | left out                         | result                                   |
|--------------------------|----------------------------------|------------------------------------------|
| `geo_no_clamp`           | `CLAMP`                          | fails `noEarlyNomem`                     |
| `geo_no_fallback`        | `FALLBACK`                       | fails `noEarlyNomem`                     |
| `geo_old_order`          | `ALLOC_FIRST`, `FALLBACK`        | fails `noEarlyNomem` and `expandBacked`  |
| `geo_old_order_fallback` | `ALLOC_FIRST`                    | fails `expandBacked`; passes `safety`    |
| `geo_old_order_needs`    | `ALLOC_FIRST`, 1 and 2 pages     | fails `expandBacked`; passes `safety`    |

With the old order of steps a failed `posix_fallocate` leaves `EXPAND_SIZE`
naming a size the file never reached.  With the retry that is not unsafe, but
every later call tries the failed size again first.

`now_needs` and `now_limit` are `expand` as it was.  `now_limit` passes.
`now_needs` fails `noEarlyNomem`: after a request for 2 pages could not grow
the file, a request for 1 page that would have fitted was refused too, because
`EXPAND_SIZE` was left at the size that failed.  Growing the file first
removes that as well.

Not modelled: `posix_fallocate` failing at one moment and succeeding later
(the model's file limit is fixed), and the cost of growth itself.

### Extent growth under weak memory (ARM)

`extent_wm.qnt` puts `expand`, `resize_extent`, `insure_in_range`,
`insure_fit`, `alloc_new_data`, `release_prev_extents` and the guard
(`AFA` / `AFS` on `accessors`) on the view-based memory model of
`split_alloc_wm.qnt`.  The words of the file (`SIZE`, `EXPAND_SIZE`,
`DATA_ALLOC`, a published slot index) and the words a handle's threads share
(`base->current`, `base->prev`, `accessors`, `releasing`, each extent's
`next`) are locations with a history of writes.  The file length, the
mappings and the fields of `extent_s` set before it is linked stay
sequentially consistent.  A word of the file is read through
`view.extent->array`, so its load is ordered after the load of that extent
pointer (an address dependency); without this the model reports a `SIZE`
older than the extent it was read through, which ARM does not allow.

Options for the C (all false is the code as it is now):

| constant      | meaning                                                                  |
|---------------|--------------------------------------------------------------------------|
| `GUARD_FENCE` | `ORDER_READS()` after the guard's `AFA`, before the call reads `base->current` |
| `REL_FENCE`   | `ORDER_READS()` in `release_prev_extents` after each read of `base->current`   |
| `CUR_ACQ`     | every read of `base->current` is an `ALOAD`                              |
| `PUB_ACQ`     | a reader loads the published slot index with acquire                    |

The code as it is fails on ARM, in two ways, both needing two threads that
share a handle (processes have their own `accessors` and extent list):

- **`accessors` read stale.**  A thread's guard adds to `accessors` and
  then reads `base->current`; the releaser has moved `base->current` and
  reads `accessors`.  Each RMW is acquire+release, which does not keep a
  later load from being satisfied before the store, so each thread can see
  the other's old value: the releaser sees `accessors` 1, unmaps the old
  extent, and the other thread uses it.  This is the store-buffering
  pattern; x86, where every locked instruction is a full fence, cannot do
  it.
- **`head->next` read stale.**  `release_prev_extents` reads
  `base->current`, finds it is not `head`, and reads `head->next`.  Nothing
  orders the second load after the first, so it can still return NULL, and
  the `CAS` on `base->prev` then sets it to NULL.

`ORDER_READS()` in both places (`GUARD_FENCE` and `REL_FENCE`) fixes both;
either alone does not.

```bash
quint verify extent_wm.qnt --main ewm_2thread_small_fix --backend tlc --invariant safety
```

| module                         | setup                                         | fences | states | result |
|--------------------------------|-----------------------------------------------|--------|--------|--------|
| `ewm_2thread_now`              | 2 writers sharing a handle, 2 allocations each | none   | 15.7k  | fails: `base->prev` becomes NULL |
| `ewm_2thread_guard_only`       | the same                                      | guard  | 15.0k  | fails: `base->prev` becomes NULL |
| `ewm_2thread_rel_only`         | the same                                      | release | 1.13M | fails: `extent_s` used after it was freed |
| `ewm_2thread_fix`              | the same                                      | both   | >37.9M | no violation; stopped at depth 81, 3.45M queued |
| `ewm_wr_now`                   | a writer and a reader sharing a handle        | none   | 15.2k  | fails: `base->prev` becomes NULL |
| `ewm_wr_fix`                   | the same                                      | both   | 56k    | passes |
| `ewm_xproc_now`                | a writer and a reader, a handle each          | none   | 90k    | passes |
| `ewm_xproc_fix`                | the same                                      | both   | 65k    | passes |
| `ewm_2thread_small_now`        | 2 writers sharing a handle, 2 and 1 allocations | none | 15.2k  | fails: `base->prev` becomes NULL |
| `ewm_2thread_small_guard_only` | the same                                      | guard  | 14.2k  | fails: `base->prev` becomes NULL |
| `ewm_2thread_small_rel_only`   | the same                                      | release | 690k  | fails: `extent_s` used after it was freed |
| `ewm_2thread_small_fix`        | the same                                      | both   | 8.0M   | passes |

Across processes the current code passes: a stale `SIZE` or extent pointer
only sends a call round `resize_extent` again, and no reader reported a
published slot out of range.

Not modelled: a size limit and geometric growth (growth is a fixed page per
expansion), `posix_fallocate` failing, load buffering and compiler
reordering, and more than one reader thread.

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
`confirmed_empty()` is not modelled; `queue_reuse_wm.qnt` below covers
these), and it describes the hardware, not
what a compiler may do with racy plain accesses.

### Node reuse under weak memory: free list and LIFO stack

`queue_reuse_wm.qnt` adds what `weak_mem.qnt` leaves out: nodes taken from
the free node list (`realloc_pooled_mem`) or fresh, the adaptive LIFO stack
(`lifo_add`, `lifo_remove`, `remove_top`), `deq` choosing between the stack
and the FIFO, and each removed node going back on the free list with
`add_end( node, FREE_TAIL )`.  The memory model is the one of
`split_alloc_wm.qnt`.

A node has to go round the free list and come back to the same place before
it can be mistaken for its earlier self, which takes more steps than TLC can
explore from an empty queue.  `SEED` starts the model just after such a
past, given as memory histories: node 2 was on top of the stack (`"lifo"`)
or the head of the item queue (`"fifo"`) with an item, `STALE`, that has
since been removed; node 2 has been freed, reused for item `Z`, and is in
the same place again.  One dequeuer starts inside `deq()` holding a
`DEQ_SEM` token it took before all that and has seen nothing since.  (It
cannot have waited on the semaphore later: that acquire would order all its
loads after the reuse.)

The code before the fix failed on ARM, on both paths, in the same way as
the allocator's free list (`split_alloc_wm.qnt`):

- **`lifo_remove`** reads `STACK_HD_CNT` and `STACK_HEAD` with independent
  plain loads.  The head can come from the older write that put node 2 on
  top the first time while the counter is current.  The node's value, read
  through that head, is then its previous life's, `STALE`, and the `DWCAS`
  on (2, counter) succeeds: an item already removed is returned again and
  `Z` is lost.
- **`fifo_remove`** reads `HEAD_CNT` and `HEAD` the same way, and
  `next_item` follows node 2's old next pointer to `STALE`.
  `remove_front`'s `ORDER_READS()` comes too late, after the item has been
  read.

`ORDER_READS()` after the two loads, in `lifo_remove` (`STACK_OR`) and in
`fifo_remove` (`HEAD_OR`), fixes each path; both are now in `src/shared_q.c`.
On x86 the loads cannot be reordered and the fences cost nothing.

```bash
quint verify queue_reuse_wm.qnt --main qrw_lifo_fix --backend tlc --invariant safety
```

| module               | seed   | enqueuers x items, dequeuers | fixes   | states | result |
|----------------------|--------|------------------------------|---------|--------|--------|
| `qrw_lifo_now`       | lifo   | 0, 1 (stalled)               | none    | 129    | fails: `STALE` returned |
| `qrw_fifo_now`       | fifo   | 0, 1 (stalled)               | none    | 145    | fails: `STALE` returned |
| `qrw_lifo_headonly`  | lifo   | 0, 1                         | FIFO    | 129    | fails |
| `qrw_fifo_stackonly` | fifo   | 0, 1                         | LIFO    | 145    | fails |
| `qrw_lifo_fix`       | lifo   | 0, 1                         | both    | 103    | passes |
| `qrw_fifo_fix`       | fifo   | 0, 1                         | both    | 91     | passes |
| `qrw_lifo_fix_e2d`   | lifo   | 1 x 2, 2                     | both    | >5.1M  | no violation; stopped after 51 min at depth 42, 1.4M queued |
| `qrw_fifo_fix_e2d`   | fifo   | 1 x 2, 2                     | both    | >11.0M | no violation; stopped after 105 min at depth 54, 2.1M queued |
| `qrw_lifo_none`      | none   | 1 x 2, 2                     | none    | 1.4M   | passes |
| `qrw_fifo_none`      | none   | 1 x 2, 2                     | none    | 2.3M   | passes |

The `_none` runs pass even without the fix: with no past, no node comes
back to the same place within the runs TLC can finish.  They check the
rest of the model (free list, stack, `deq`) for faults, duplicates and
loss.

Not modelled: COUNT and LEVEL (the choice of `lifo_add` is fixed per
configuration), events, timestamps, extents, and the intermediate writes of
the seeded past (leaving them out only removes values a load could return).

### What the tails of the node lists may name

`node_lists_wm.qnt` models only the lists of nodes: `add_end`, and
`realloc_pooled_mem` with `remove_front`, on the spare nodes ("F") and one
other list ("Q", the items or the events).  `queue_reuse_wm.qnt` has the same
steps but stores a node's slot and number in one step, numbers from 1, and
has no invariant about the tail.  Two faults in 0.21.3 and earlier hid
behind that, found while proving the Rust version of these lists:

- **The first spare node had the number 0** (`FIRST = 0`), which is also
  what a cleared node holds.  Used again, the node is cleared and then gets
  its slot and its number in two stores.  Between them it is once more
  (node, 0), what the tail of the free list named at the start, and the
  `DWCAS` of a process that read the tail then succeeds: its node is linked
  after one that is about to join another list.  It is lost to the free list
  (`kept`), and the next add to the other list moves that tail on with a
  number that is not its node's.  This needs no weak memory: it can happen on
  x86_64.  `ID_CNTR` now starts at 1.
- **`add_end` moved a tail on with one plain 16 byte load** of the slot and
  number after it (`HELP_OR = false`).  Before ARMv8.4 that is two loads, and
  the tail could get the new slot with the old number (`tailRight`).  Nothing
  that expects the one or the other then succeeds, and every later `add_end`
  spins.  It now uses two `ALOAD`s, slot first, as `help_tail` does.

`safety`: no bad node, a tail that names the last node has its number
(`tailRight`), no node is on both lists (`apart`), and every node added is on
its list unless it was taken off again (`kept`).

```bash
quint verify node_lists_wm.qnt --main nlw_help --backend tlc --invariant safety
```

| module             | processes                      | states | result |
|--------------------|--------------------------------|--------|--------|
| `nlw_first_before` | free; free and reuse           | 407k   | fails: `kept` |
| `nlw_first`        | the same, numbers from 1       | 4.63M  | passes |
| `nlw_help_before`  | 2 add to one list              | 12k    | fails: `tailRight` |
| `nlw_help`         | the same, ordered loads        | 61k    | passes |
| `nlw_help_3p`      | 3 add to one list              |        | no violation in 20,000 random runs |
| `nlw_both`         | 2, each free and reuse         |        | no violation in 20,000 random runs |
| `nlw_3p`           | free; free; reuse              |        | no violation in 20,000 random runs |

The witnesses `neverReused` (`nlw_first`) and `neverHelping` (`nlw_help`) are
violated, so the first node is used again and tails are moved on.

### Reading the head item under weak memory

`queue_head_wm.qnt` models `shr_q_head`: reading the added time and unique
id of the first item while a dequeuer removes items and an enqueuer reuses
their data slots.  A remove takes the item with a DWCAS on `HEAD` and
`HEAD_CNT` and frees the data slot after it, so the peek reads `HEAD_CNT`,
`HEAD`, the node after `HEAD`, its data slot and the slot's header, then
`ORDER_READS()` and `HEAD_CNT` and `HEAD` again, and trusts the header only
if both are unchanged.  A header read from a reused slot was written after
the remove's DWCAS; the fence makes the re-read see that DWCAS.

The model has one enqueuer, one dequeuer and one peeker, three items through
two data slots (the third reuses the first's slot), and fresh nodes (node
reuse on these reads is `queue_reuse_wm.qnt`'s).  Loads whose address comes
from an earlier load are ordered after it, as on ARM.  `safety` is that
every id returned was at some moment the first item's, that items are
removed in order, and no faults.  The witnesses `neverReused` and
`neverPeeked` are violated, so slots are reused and peeks return ids.

```bash
quint verify queue_head_wm.qnt --main qhw_reuse1 --backend tlc --invariant safety
```

| module                  | peeks | validate | fence | states | result |
|-------------------------|-------|----------|-------|--------|--------|
| `qhw_reuse1`            | 1     | yes      | yes   | 1.08M  | passes |
| `qhw_reuse`             | 2     | yes      | yes   | 3.20M  | passes |
| `qhw_reuse_no_validate` | 2     | no       | yes   |        | fails: an id that was never the first item's |
| `qhw_reuse_no_fence`    | 2     | yes      | no    |        | fails: an id that was never the first item's |

The adaptive LIFO stack's path in the C reads `STACK_HD_CNT` and
`STACK_HEAD` the same way and is not modelled separately.  The time and id
are one word here; the C reads three, all validated by the same re-read.

`queue_head_empty_wm.qnt` is about the other answer, "empty".  `shr_q_head` looks
at the item queue and then at the adaptive LIFO stack.  Up to 0.21.5 two empty
looks were believed, but an item can be added to the queue after the first,
and the last one leave the stack before the second.  Now `confirmed_empty`,
which a remove uses, has to agree: the stack is empty, then the queue, and
`STACK_HD_CNT` has not changed.  In the model the others add, push and remove
at will but never take the last item, so any "empty" is wrong.

```bash
quint verify queue_head_empty_wm.qnt --main qhe_stack --backend tlc --invariant safety
```

| module           | others x calls | the first item is on | states | result |
|------------------|----------------|----------------------|--------|--------|
| `qhe_stack`      | 1 x 6          | the stack            | 288k   | passes |
| `qhe_queue`      | 1 x 6          | the queue            | 58k    | passes |
| `qhe_two`        | 2 x 2          | the stack            | 246k   | passes |
| `qhe_two_looks`  | 1 x 4          | the stack            |        | fails: the code up to 0.21.5 |
| `qhe_no_recheck` | 1 x 4          | the stack            |        | fails: `STACK_HD_CNT` not read again |

The witnesses `neverItem`, `neverStale`, `neverConfirms` and `neverHelps` are violated
in `qhe_stack`, and `neverEmpty` in `qhe_nothing`, an empty queue left alone.

`queue_reserve_wm.qnt` models `reserve_buffer`: a remove reads the size of the
first item while it is still on its list, so that one for which there is no
memory stays there.  Another remove may take the item meanwhile, and its node
and data slot be used again; `free_data_slots` also writes a link over the
size.  The size is used only if `HEAD` and then `HEAD_CNT` are unchanged.

`safety`: a buffer is made, or `SH_ERR_NOMEM` returned, only for the size of an
item that has been the first; a remove that succeeds has made its buffer for the
item it took, and took the first; and none is left behind.

```bash
quint verify queue_reserve_wm.qnt --main qrs_lifo --backend tlc --invariant safety
```

| module                | what                                          | states | result |
|-----------------------|-----------------------------------------------|--------|--------|
| `qrs_fifo`            | 3 adds, 2 removers, 2 data slots, 3 nodes     | 2.3M   | passes |
| `qrs_lifo`            | the same on the stack, 2 nodes                | 1.9M   | passes |
| `qrs_fifo_1ds`        | one data slot, 2 nodes                        | 75k    | passes |
| `qrs_lifo_1ds`        | one data slot, 1 node                         | 19k    | passes |
| `qrs_*_cnt_first`     | `HEAD_CNT` looked at before `HEAD`            |        | fails: a buffer for what was never the first item |
| `qrs_*_cnt_only`      | `HEAD` not read again                         |        | fails: the same |
| `qrs_*_head_only`     | `HEAD_CNT` not read again                     |        | fails: the same |
| `qrs_*_plain`         | the size by plain loads, without a fence      |        | fails: the same |
| `qrs_fifo_no_check`   | neither read again                            |        | fails: the same |

`qrs_*_cnt_first` was the first version of the code, and the model found the
fault.  `HEAD_CNT` and `HEAD` are first read by plain loads, so on ARM the head
may be the older one; if the same node came back to the head between the two
looks, both matched.  `shr_q_head` looks at `HEAD_CNT` first too, but reads both
with `ALOAD` to begin with, so its head is never the older one.  The witnesses
`neverReused`, `neverNodeReused`, `neverStale` and `neverRetried` are violated in
`qrs_fifo` and `qrs_lifo`.  The adder's operations are one step each.  TLC takes
up to 8 GB for each run: do not run the two large ones at once.

## A process killed inside a queue call

`queue_crash.qnt` lets a process die between any two steps of an add or a
remove.  With `FIXED = false` it is the protocol of 0.20.1, in which `COUNT`,
`DEQ_SEM` and `ENQ_SEM` were each changed in a step of their own and had to
agree with the list; with `FIXED = true` it is the one in `src/shared_q.c` now
(rules C1-C5 at the top of the file): sequence numbers in the nodes give the
depth, the list alone says whether there is an item, and the semaphores only
wake sleepers.  Nodes are reused at once.  The timer (C5) is enabled only after a
crash, so a wake-up lost without one shows as a stranded item.

`safety`: no item is removed twice, none is left while a consumer lives,
`shr_q_count` is the depth at every moment, the limit is kept, no producer
sleeps by a queue with room, and "empty" is only reported when it is true.

A remove that says "empty" compares `HEAD` with `TAIL`, and then `help_tail`
reads `TAIL` again to look behind it.  Up to 0.21.4 nothing checked that it was
still the same node.  The model missed that until then, as it looked behind the
node that `HEAD` had named, which the code did not.  `new_other_node` is the code
of 0.21.4.

```bash
quint verify queue_crash.qnt --main new_writer_dies --backend tlc --invariant safety
```

| module                 | what                                     | states | result |
|------------------------|------------------------------------------|--------|--------|
| `old_nocrash`          | 0.20.1, nobody dies (`oldSafety`)        | 3.4k   | passes |
| `old_writer_dies`      | 0.20.1                                   |        | fails: `noStrand`, `countRight` |
| `old_reader_dies`      | 0.20.1                                   |        | fails: `noStrand`, `countRight` |
| `old_room`             | 0.20.1, one place                        |        | fails: `noLostRoom` |
| `new_nocrash`          | 2 producers, 2 consumers                 | 3.4M   | passes |
| `new_nocrash_reuse`    | 2 producers x 2, nodes reused            | 17.6M  | passes |
| `new_nocrash_2readers` | 1 producer x 3, 2 consumers, nodes reused | 3.8M  | passes |
| `new_writer_dies`      | 2 producers x 2                          | 29.6M  | passes |
| `new_reader_dies`      | 1 producer x 3, 2 consumers              | 6.3M   | passes |
| `new_both_die`         | one of each may die                      | 8.2M   | passes |
| `new_no_memory`        | 1 producer x 2, 2 consumers, one finds no memory for an item | 302k | passes |
| `new_no_memory_2writers` | 2 producers, the same                  | 4.0M   | passes |
| `new_no_memory_keeps`  | it does not post the token it took       |        | fails: `noStrand`, with no crash |
| `new_no_help`          | without moving `TAIL` on (C3)            |        | fails: `noFalseEmpty` |
| `new_no_recheck`       | without re-reading `HEAD_CNT` (C3)       |        | fails: `noFalseEmpty` |
| `new_other_node`       | "empty" from a `TAIL` that has moved on (C3) |     | fails: `noFalseEmpty`, 1 producer and 1 consumer |
| `new_token_late`       | token taken after the list operation (C4) |       | fails: `noLostRoom`, with no crash |
| `new_no_timer`         | without C5                               |        | fails: `noStrand` |

`new_token_late` was the first version of the fix; the model found the lost
wake-up.  Not modelled: the adaptive LIFO stack and the event queue, which
follow the same rules.  `shrq_harness/shrq_killtest` kills a real process after
every instruction of a call, in those modes too.

### Under weak memory

`queue_crash_wm.qnt` is the new protocol with each load a step of its own and
the view-based ARM memory of `queue_reuse_wm.qnt`: an `ALOAD` or
`ORDER_READS()` is ordered, a plain load may return an old value.  Nodes are
reused at once, and `shr_q_count` runs as a process of its own.

`safety`: no bad node or number, no add past the limit, each remove takes the
first item, no remove says "empty" that has seen an item linked behind `HEAD`,
every count is the depth at some moment during the call, nothing is
left while a consumer lives, and no producer sleeps by a queue with room.  The
witnesses `neverStale` (`qcw_s_reuse`, `qcw_s_writer_dies`, `qcw_s_count`) and
`neverReused` (`qcw_s_reuse`, `qcw_reuse`) are violated, so old values are read
and nodes are reused.

```bash
quint verify queue_crash_wm.qnt --main qcw_s_writer_dies --backend tlc --invariant safety
```

| module              | what                                         | states | result |
|---------------------|----------------------------------------------|--------|--------|
| `qcw_s_writer_dies` | 1 producer x 2, may die; 1 consumer          | 111k   | passes |
| `qcw_s_reader_dies` | 1 producer, 2 consumers, one may die         | 672k   | passes |
| `qcw_s_1p2c`        | 1 producer, 2 consumers                      | 650k   | passes |
| `qcw_s_reuse`       | 1 producer x 3, 1 consumer, room for one     | 2.5M   | passes |
| `qcw_s_count`       | an add, a remove and a count                 | 68k    | passes |
| `qcw_s_count_dies`  | the same, the producer may die               | 83k    | passes |
| `qcw_count`         | 1 producer x 2, 1 consumer, a count          | >5.9M  | no violation; stopped at depth 47, 1.0M queued |
| `qcw_writer_dies`   | 2 producers, one may die; 1 consumer         | >10.0M  | no violation; stopped at depth 47, 1.0M queued |
| `qcw_other_node`    | "empty" from a `TAIL` that has moved on       |        | fails: "empty" by one who knows of an item |
| `qcw_plain_count`   | plain loads for the `ALOAD`s and fences      |        | fails: a count that never was |
| `qcw_no_validate`   | `queue_depth` without its second reads       |        | fails: a count that never was |

So two producers are not checked to the end under weak memory.
The two that were stopped were run before `SAME` was added, and not since.
Of the larger configurations, `qcw_reuse`, `qcw_2p1c` and `qcw_reader_dies`
have only been simulated, and `qcw_1p2c` and `qcw_count_dies` have no result.

## Which waiting removes a prod ends

`queue_prod.qnt` checks `shr_q_prod`, which raises `PRODS` and posts a token, and
the removes that wait (rules P1-P3 at the top of the file).  `safety`: no wait
ends without an item unless somebody prodded during the call; at rest, no call
sleeps that was counted by `shr_q_call_count` before the prod, and nobody sleeps
by an item.  `neverWaitsAfter` is violated for `prod_now`: calls do wait after a
prod.

```bash
quint verify queue_prod.qnt --main prod_now --backend tlc --invariant safety
```

| module           | what                                                  | states | result |
|------------------|-------------------------------------------------------|--------|--------|
| `prod_now`       | 3 callers x 2, an add, a prod                         | 1.2M   | passes |
| `prod_twice`     | 2 callers x 2, two adds, two prods                    | 1.7M   | passes |
| `prod_chain`     | 3 callers, all asleep or about to be, one prod; no timer | 1.2k | passes |
| `prod_0_21_4`    | ends whenever `PRODS` is not 0                        |        | fails: `noEarlyEnd` |
| `prod_read_late` | `PRODS` read after the call is counted (P1)           |        | fails: `allEnded` |
| `prod_no_pass`   | `prod_chain`, but no token for the next one (P2)      |        | fails: `allEnded` |
| `prod_no_timer`  | without P3                                            |        | fails: `allEnded`: a later call took the token |

List operations are atomic here, and memory is sequentially consistent.

## Which add tells the listener

`queue_signal.qnt` checks that an add to an empty queue always leads to an
arrival signal (`shr_q_listen`) or `SQ_EVNT_NONEMPTY` event. An add links its
item and then looks whether the queue was empty; the listener takes items until
it finds none, and sleeps until a signal comes. The rules are N1-N3 at the top
of the file. `noSleeper` (in `safety`): at rest, the listener is not asleep with
an item on the queue. `neverExtra` is violated: it can be woken for nothing.

```bash
quint verify queue_signal.qnt --main sig_now --backend tlc --invariant safety
```

| module            | what                                               | states | result |
|-------------------|----------------------------------------------------|--------|--------|
| `sig_now`         | 3 producers x 2                                    | 2.1M   | passes |
| `sig_lifo`        | the same, one pushing on the stack                 | 394k   | passes |
| `sig_lifo2`       | 4 producers, two pushing on the stack              | 36k    | passes |
| `sig_0_21_0`      | everything on the queue but one's own item counts  |        | fails: two adds at once |
| `sig_count_stack` | N1, but counting the stack too                     |        | fails |
| `sig_no_fence`    | `HEAD_CNT` may be an old value (N3)                |        | fails |

List operations are atomic here, and N3 is a switch, not a memory model.

### The same under weak memory (ARM)

`queue_signal_wm.qnt` has each load of the look before (`HEAD_CNT` in
`fifo_add`, `list_depth` in `lifo_add`) and of the listener's
`confirmed_empty` as a step of its own, and each full fence as a switch. The
question is a store buffer race: an add links its item and then reads
`HEAD_CNT`; the listener has raised `HEAD_CNT` and then reads the links. If
both can read the old value, the add keeps quiet and the listener sleeps.

```bash
quint verify queue_signal_wm.qnt --main sigw_2p --backend tlc --invariant safety
```

| module                 | what                                                  | states | result |
|------------------------|-------------------------------------------------------|--------|--------|
| `sigw_1p`              | 1 producer x 3                                        | 176k   | passes |
| `sigw_2p`              | two adds at once                                      | 119k   | passes |
| `sigw_push`            | 1 producer x 2, pushing on the stack                  | 7k     | passes |
| `sigw_2push`           | two pushes at once                                    | 40k    | passes |
| `sigw_mixed`           | an add to the item queue and a push at once           | 602k   | passes |
| `sigw_other`           | 1 producer x 2; another process also removes          | 132k   | passes |
| `sigw_other_mixed`     | `sigw_mixed`, and another process also removes        | >1.0M  | no violation; not finished, at depth 26 |
| `sigw_no_add`          | no fence between the link and `HEAD_CNT`              |        | fails: asleep by an item |
| `sigw_no_push_depth`   | neither fence of a push                               |        | fails: asleep by an item |
| `sigw_no_push`         | no fence after the push                               | 727k   | passes |
| `sigw_no_depth`        | no fence before `list_depth` reads again              | 602k   | passes |
| `sigw_no_empty`        | `confirmed_empty` without its fences                  | 22k    | passes |
| `sigw_no_empty_mixed`  | the same, for `sigw_mixed`                            | 702k   | passes |
| `sigw_plain`           | `confirmed_empty` with fences, its own loads plain    | 16k    | passes |
| `sigw_plain_mixed`     | the same, for `sigw_mixed`                            | 640k   | passes |
| `sigw_plain_no_empty1` | the same, also without its first fence                |        | fails: asleep by an item |
| `sigw_plain_no_empty`  | plain loads and no fences                             |        | fails: asleep by an item |

So the fence after the link in `fifo_add` is needed, and a push needs one of
its two. The listener is safe twice over: its three fences together are enough,
and so are its `ALOAD`s, because an ordered load that reads the DWCAS this
process made itself orders the loads after it behind that DWCAS. The fence that
0.21.1 added at the start of `confirmed_empty` is therefore a precaution and not a fix.

`neverStale` and `neverExtra` are violated for `sigw_1p`: old values are read,
and the listener is sometimes woken for nothing.

**Not modelled**, for signals: `SQ_EVNT_NONEMPTY` as an event, that is a
listener that subscribes again (a change of `FLAGS`) while an add is deciding,
and the event queue; a process killed between linking its item and sending the
signal, in which case nobody sends it; and node reuse, which
`queue_reuse_wm.qnt` and `queue_crash_wm.qnt` have.

## Shared map (proposed protocol)

`shared_map.qnt` is a design model, written before the code: it describes
the bucket and growth protocol that the core of `src/shared_map.c` now
follows (`probe`, `fetch_pair`, `map_store`, `map_take`, `map_lookup`,
`migrate_bucket`). The rules (R1 to R6) are listed at the top of the file
and again above those functions. In short:

- a slot is published only by a CAS on the bucket word `(bitmap, version)`
- the slot word `(pair, token)` decides an entry's value and its death;
  a dead slot is absent and nobody waits for the remover
- a hit is acted on only after re-reading the bucket word
- readers copy and then validate; pairs are freed at once, with no accessor
  counts
- a key comparison that does *not* match is trusted only if the slot word is
  unchanged afterwards (R4b): the block may have been freed and reused for
  another key while the key it was compared with is still in the map
- growth freezes the old bucket word, freezes each slot, copies old slot `i`
  to destination slot `i`, then marks the bucket done; any number of
  helpers may do this at once
- an emptied slot keeps the token of the entry it had, and a helper copies
  only into a slot that was never used (R5e)
- an operation that sees growth first migrates the old bucket for its key

A ghost map `spec` is updated at each linearisation point. `safety` is:

| invariant     | meaning                                                      |
|---------------|--------------------------------------------------------------|
| `matchesSpec` | the visible entries are exactly `spec`                       |
| `noFault`     | every get / failed add / failed remove reported something that was true of `spec` during the call; no double free |
| `noDangling`  | no visible entry refers to a freed or reused pair            |
| `uniqueKeys`  | a key is published in at most one slot                       |
| `noLeak`      | at quiescence no pair is leaked and no slot is stranded      |

All configurations below were checked exhaustively with TLC and hold:

| module             | setup                                              | states |
|--------------------|----------------------------------------------------|--------|
| `map_churn`        | remove+add, put, get on one key; slots are reused  | 111k    |
| `map_add_add`      | two adds of one key, a remove and a get            | 23k    |
| `map_reuse`        | a replace frees a pair that an add of another key reuses, against a get | 8k |
| `map_grow_get`     | growth against two gets                            | 19k    |
| `map_grow_put`     | growth against a replace of a key being moved      | 41k    |
| `map_grow_remove`  | growth against a remove of a key being moved       | 29k    |
| `map_grow_grow`    | two growers, so migration is helped                | 59k    |
| `map_grow_twice`   | two successive growths, one slot per bucket        | 162k   |
| `map_nomem`        | no table left to grow into                         | 1k     |
| `map_fail_mem`     | no pair left: an add and a put are refused until a remove frees one; gets run alongside | 526k |
| `map_grow_3`       | two helpers and a remove of a moved key            | 32.3M  |
| `map_grow_late`    | a helper that stops while the key it moves is moved by others and removed, and a second remove of it | 7.1M |
| `map_grow_late_put` | the same with a replace in place of the second remove | 11.0M |
| `map_grow_3put`    | two helpers and a replace of a moved key           | 57.1M  |

Each rule removed in turn fails, which shows the model can see its absence:

| module              | rule removed                           | first failures            |
|---------------------|----------------------------------------|---------------------------|
| `map_no_freeze_put` | R5b freeze each slot before copying    | `matchesSpec`, `noDangling`, `noLeak`, double free |
| `map_done_first`    | R5c read destination word, then check done | `noDangling`, `matchesSpec`, `noLeak` |
| `map_forget_token`  | R5e an emptied slot keeps its token, against a second remove | double free |
| `map_forget_token_put` | the same, against a replace          | `matchesSpec` (the new value is lost) |
| `map_no_validate`   | R3 re-read the bucket word on a hit    | `matchesSpec`, `noFault`  |
| `map_no_help`       | R6 migrate the old bucket first        | `noFault` (wrong get result) |
| `map_no_mismatch_check` | R4b re-read the slot after a key mismatch | `noFault` (present key reported absent) |

R4b was found while writing the C: the first version of the model had no
configuration in which a second key reused a freed pair, so the gap was
invisible. `map_reuse` is that configuration.

R5e was missed by the model for longer. Up to 0.21.6 an emptied slot went back
to (0, 0), and a helper that found the old bucket done took back a slot it had
written that was never published. In between, the slot holds a live entry with
the old token, and a remove or a replace that had read the slot before the
entry was removed finds what it expects and succeeds as well. That takes a
helper, a second caller for the same key and somebody who has removed it, all
at once, and no configuration had all three. `map_grow_late` and
`map_grow_late_put` do; `map_forget_token` and `map_forget_token_put` are the
same with the old rule, and fail. It was found by a proof of the map for any
number of threads, not by this model: a configuration shows only what its few
threads can do.

With `EVICT = false` (a map without a limit, or one created with
`SM_FAIL_WHEN_FULL`) an add or put that finds no pair, or a full bucket and
no table to grow into, is refused with `nomem` and changes nothing.
`map_nomem` and `map_fail_mem` cover both; the witness `neverRefused` is
violated in `map_fail_mem`, which shows a refusal is reached.

Three witnesses (`neverGrown`, `neverQuiet`, `neverLate`) are expected to be
violated; they confirm that growth completes, every call returns, and a
helper comes late to a slot that has been emptied. `neverWithdrawn`, the old
way of taking a slot back, is violated only in `map_forget_token`.

Limits of this model:

- at most 3 processes, 2 slots per bucket and 3 tables; buckets of 20 slots
  and long runs are not covered
- sequentially consistent; see the next section for weak memory
- the C differs in ways the model does not cover: entries carry a hash tag,
  the destination bucket of a moved entry comes from the hash stored in the
  pair, a bucket holds 20 entries, an index may be made of several
  segments of buckets, retired indexes are released through a deferred list
  guarded by a count of calls in progress, and which entry eviction
  prefers (size class, sampling) is not modelled
- the allocator, table allocation and extent growth are not modelled
- `update` / `delete` with a caller's token and vectors are not modelled
- a process that stops for ever mid-call is not modelled; by construction it
  can leave a slot unusable, but nothing waits on it

### Eviction

The same model covers eviction in a map with a size limit (`EVICT = true`;
rules E1 to E3 at the top of the file). The allocator is abstracted to the
pool of pairs; its own model is `split_alloc.qnt`.

- E1: with no pair left, scan buckets from a shared hand (each after its old
  bucket has been migrated), choose the entry with the lowest token, mark it
  dead as a remove does, clear its bit, empty its slot. The evictor keeps
  the pair for its own entry; it is not returned to the allocator.
- E2: with the bucket full and no table to grow into, evict the lowest
  token in that bucket and free its pair.
- E3: an entry is a candidate only if the bucket word is unchanged after the
  bucket's slots were read.

An eviction updates the ghost map at the step that marks the entry dead, so
`matchesSpec` and `noFault` treat it as a remove by another caller. All of
these hold, checked exhaustively:

| module             | setup                                                        | states |
|--------------------|--------------------------------------------------------------|--------|
| `map_evict_mem`    | an add evicts for memory, against two gets and a remove      | 102k    |
| `map_evict_two`    | two adds evict at once and may choose the same victim        | 597k   |
| `map_evict_claim`  | a remove frees a pair, one add claims a slot with it, another must evict | 515k |
| `map_evict_bucket` | E2: full bucket, no table to grow into, against a put and a get | 533k |
| `map_evict_grow`   | E1 while two adds grow the index                             | 75.1M  |

`map_evict_no_validate` (E3 off) fails `noFault`, `noDangling`,
`matchesSpec` and `noLeak`: the evictor takes the pair of an insert that has
claimed a slot but not yet published it, and one pair then has two owners.
The random simulator did not find this in 20,000 runs; TLC did.

The witness `neverEvicted` is violated in every eviction configuration.

Not modelled: the choice among candidates by size class, the sample size and
scan limit, splitting the evicted block, and the decision whether to grow.

### Scan

A `scan` operation walks the whole map with a cursor, as `shr_map_scan`
does. The cursor is a position in reverse-bit order of the largest table:
its bucket in a table of 2^t buckets is the low t bits of the position
reversed. A bucket of the table, and the two buckets it splits into when
the table doubles, are adjacent in that order, so the cursor stays valid as
the index grows, and a scan that resumes mid-bucket after growth re-reads at
most the earlier slots of the second half. The index never shrinks, so
plain bucket order would also be correct, but it would return again every
key of every bucket already passed that moves to the upper half.

- S1: walk buckets in cursor order; read a bucket of the current table only
  after its old bucket has been migrated (R6).
- S2: copy the pair, then re-read the slot, which must still hold the same
  entry; a key outside the filter is trusted only then (R4b).
- S3: re-read the bucket word before returning an entry (R3).

The filter (`key` of the scan operation; it returns keys `>=` it) stands for
a key prefix. Two ghosts check the scan: when it ends, every key that was
present throughout it must have been returned (`scan missed a key present
throughout`), and each value returned must be one its key had at some moment
of the scan. Duplicates are allowed. All of these hold, checked
exhaustively:

| module                | setup                                                       | states |
|-----------------------|-------------------------------------------------------------|--------|
| `map_scan_grow`       | a scan across growth, while a moved key is replaced          | 35k    |
| `map_scan_grow_twice` | a scan across two growths, one slot per bucket               | 78k    |
| `map_scan_churn`      | remove + add of one key and a replace of another             | 87k    |
| `map_scan_claim`      | a slot emptied and claimed, not yet published, while read   | 13k    |
| `map_scan_reuse`      | filtered: the wanted key's pair is replaced, freed and reused for a key outside the filter | 2k |
| `map_scan_dup`        | a returned key moves past the cursor when the index grows    | 24k    |

Each rule removed fails `safety`:

| module                       | rule removed                       | failure |
|------------------------------|------------------------------------|---------|
| `map_scan_no_validate`       | S2 re-read the slot after the copy | key present throughout missed |
| `map_scan_no_mismatch_check` | R4b for the filter                 | key present throughout missed |
| `map_scan_no_word_check`     | S3 (R3) re-read the bucket word    | value the key never had (an unpublished claim) |
| `map_scan_no_help`           | S1 (R6) migrate the old bucket first | key present throughout missed |

Witnesses: `neverScanned` and `neverScanGrew` are violated in
`map_scan_grow` and `map_scan_grow_twice` (scans finish, and finish in a
larger table than they began in); `neverScanDup` is violated only in
`map_scan_dup`.

Not modelled: the token filter (it reads only the entry word, which S2
confirms), call boundaries between entries (the cursor carries the whole
state), and the release of retired indexes between calls.

## Splitting allocator

`split_alloc.qnt` models the allocation path the map uses
(`alloc_exact_data`, `pop_freed_class`, `reuse_data_slots`,
`free_data_slots`, `alloc_new_data`). Unlike in `data_alloc.qnt`, a block
changes size: a block popped from a larger class is halved until it fits and
each upper half is pushed onto the free list of its own size. Memory is
modelled in units of the smallest block, and a ghost set per process records
the units it owns.

| invariant          | meaning                                                   |
|--------------------|-----------------------------------------------------------|
| `stacksWellFormed` | every free list ends, holds only block addresses, no cycle |
| `exclusive`        | no unit is in two free blocks, owned twice, or free and owned |
| `noLeak`           | at all times every unit below `DATA_ALLOC` is free or owned |
| `sizeRight`        | a block handed to the caller has the size asked for       |
| `allReturned`      | at the end everything is back on the free lists           |
| `noFault`          | no size is read as an address or the reverse              |

| module         | setup                                                    | result |
|----------------|----------------------------------------------------------|--------|
| `salloc_split` | 2 processes split one block of 4 units                   | holds, 53k states |
| `salloc_mixed` | 2 sizes requested; a freed piece is split again          | holds, 375k |
| `salloc_3`     | 3 processes, 2 sizes                                     | holds, 2.6M |
| `salloc_pop1`  | 3 processes, two blocks on one list, one round each      | holds, 2.5M |
| `salloc_pop`   | the same with two rounds each                            | bounded: no violation in 65M states, 25 min, not finished |
| `salloc_nomem` | nothing free and too little unused memory                | holds, 78k |

Rule removed:

| module           | rule removed                                  | fails |
|------------------|-----------------------------------------------|-------|
| `salloc_aba`     | list counter not bumped (ABA on pop)          | all of `noFault`, `stacksWellFormed`, `exclusive`, `noLeak`, `sizeRight` |
| `salloc_no_size` | popped block's size not rewritten before split | `noFault` |

Limits: 4 to 8 units of memory, 3 size classes, 3 processes; sequentially
consistent; extent growth and the size limit are a fixed amount of memory.
Blocks are never merged, in the model as in the C.

### Splitting allocator under weak memory (ARM)

`split_alloc_wm.qnt` is `split_alloc.qnt` on the memory model of
`weak_mem.qnt` and the skiplist (each word a history of timestamped writes, a
load may return any write no older than its bound, CAS and DWCAS acquire and
release). The pop's three loads (the head's low and high words, then the
top's next) are ordered by `POP`: `"fence"` is the C as it stands, plain
loads with `ORDER_READS()` after both words of the head; `"plain"` is the C
before that fix. Every other load is plain, as in the C: the push copying the
head into the block, `reuse_data_slots` and `free_data_slots` reading a
block's size, `alloc_new_data` reading `DATA_ALLOC`. A failed push DWCAS
writes the head it found into the block's first two words, as
`__atomic_compare_exchange` does. The invariants are those above, on the
latest writes.

To keep the state space finite in practice, a write no process can still
load is dropped, and timestamps are renumbered by rank after every step;
neither changes any comparison a load makes.

| module            | setup                                                  | result |
|-------------------|--------------------------------------------------------|--------|
| `sawm_split`      | 2 processes split one block of 4 units, one round each | holds, 4.3M states |
| `sawm_mixed`      | 2 sizes requested; a freed piece is split again        | holds, 34.1M |
| `sawm_pop2`       | 2 processes, two blocks on one list: one pops and frees while the other pops | holds, 290k |
| `sawm_nomem`      | nothing free and too little unused memory              | holds, 24k |

Rule removed:

| module            | rule removed                                  | result |
|-------------------|-----------------------------------------------|--------|
| `sawm_pop2_plain` | no `ORDER_READS()` in the pop                 | fails, 1.9k states |
| `sawm_pop1_plain` | the same with 3 processes                     | fails, 19k |
| `sawm_aba`        | list counter not bumped                       | fails, 96k |
| `sawm_no_size`    | popped block's size not rewritten before split | fails (`noFault`), 89 |

The plain pop fails the same way as in `shared_skiplist_wm_pool.qnt`, here on
the allocator itself and with no reuse race. One process pops block 1, writes
its size and frees it, which writes the free-list link into the block and
puts it back at the head with counter 2. The other reads the head's top
(block 1) from the initial head and the counter (2) from the latest, then
reads block 1's first word: nothing orders that read after the counter, so
it returns the size word, not the link. The DWCAS finds (block 1, 2) as read
and makes a size the list head. With `ORDER_READS()` the same race holds.

Nothing else in the path needs ordering: the push's plain loads of the head
are checked by its DWCAS, and every other plain load reads the process's own
write. That holds only because the C stores the link and counter before a
DWCAS that releases them; this model, like the others, has no promises, so
it cannot show plain stores reordered.

Limits: 2 processes, one round each (with two rounds `sawm_split` passed 8M
states without ending; three processes, splitting or popping, passed 4M to
5M without ending, and are checked only in `split_alloc.qnt`); 4 to 8 units,
3 size classes; no promises, load buffering or compiler reordering; extent
growth (`insure_in_range`) is not modelled.

## Shared map under weak memory (ARM)

`shared_map_wm.qnt` is the same proposed protocol on the memory model of
`weak_mem.qnt`. Every word is its own location, so a two-word value (bucket
word, slot) is read by two loads and can be torn, and a load may return an
older value.

The question was whether it is enough for every load of shared map state to
be an *ordered* load: one after which every later load is at least as new.
In C that is `__atomic_load_n( p, __ATOMIC_ACQUIRE )` (LDAR on ARM, a plain
MOV on x86) or `ORDER_READS()` before a plain load. A two-word value is two
ordered loads, first word then second, with no re-read.

With every load ordered, `safety` holds:

| module             | setup                                            | states |
|--------------------|--------------------------------------------------|--------|
| `wmap_churn`       | remove+add against a get, one key                | 2.5k   |
| `wmap_churn3`      | remove+add, put, get on one key                  | 14.1M  |
| `wmap_add_add`     | two adds of one key and a remove                 | 258k   |
| `wmap_reuse`       | a freed pair reused for another key, against a get | 110k |
| `wmap_grow_get`    | growth against two gets                          | 2.0M   |
| `wmap_grow_put`    | growth against a replace of a key being moved    | 11.0M  |
| `wmap_grow_remove` | growth against a remove of a key being moved     | 5.2M   |
| `wmap_grow_grow`   | two growers                                      | 9.2M   |
| `wmap_grow_late`   | `map_grow_late`: a late helper against two removes | bounded: 9.8M, 30 min, not finished |
| `wmap_grow_3`      | two helpers and a remove of a moved key          | bounded: 24.7M, 25 min, not finished (run before R4b and R5e were added) |

The bounded run of `wmap_grow_late` had not come to the late helper itself: its
witness `neverLate` was not violated in 4.5M states either. For R5e this model
shows that the rule breaks nothing else; that it is enough is checked in
`shared_map.qnt` only.

Torn reads need no extra re-read: the version in the bucket word only grows
and tokens are never reused, so a torn value can neither validate nor match
a DWCAS.

The plain-load results below were run before R4b and R5e were added. At least
one failure for each site, and the three with every load plain, have been run
again with both and still fail; the "holds" cells have not been re-run.

With every load plain, `wmap_churn_plain`, `wmap_churn3_plain` and
`wmap_grow_remove_plain` fail (a get returns a value the key never had, or
reports a present key absent). `wmap_grow_grow_plain`, which has no reader,
showed no violation in 29M states but did not finish.

With one read site plain and the rest ordered (`wmap_<setup>_p_<site>`),
every site fails in at least one setup, so none can be left plain:

| site    | loads                                   | churn | churn3 | grow_remove | grow_grow |
|---------|-----------------------------------------|-------|--------|-------------|-----------|
| `tab`   | `cur`, `prev`                           |       |        | fails       | holds     |
| `word`  | bucket word before the scan             | holds | fails  | fails       |           |
| `slot`  | slot words during the scan              | holds | fails  | holds       |           |
| `pair`  | key and value in a pair block           | fails | fails  | holds       |           |
| `valid` | re-reads that validate a hit or a miss  | holds | fails  | holds       |           |
| `mig`   | loads made while migrating a bucket     |       |        | fails       | bounded, no violation |

Assumption: a call starts with a current view, that is, loads made inside a
call do not observe memory as it was before the call began. Limits are those
of `weak_mem.qnt` (no promises, no load buffering, no compiler reordering)
and of `shared_map.qnt` (small sizes; allocator not modelled).

### Retired indexes under weak memory

`map_defer_wm.qnt` checks the deferred release of retired indexes
(`defer_index`, `release_deferred`, the `ACCESSORS` count in the map header)
on the same memory model, with the reads of `CURRENT_IDX` and `PREV_IDX`
from `locate_bucket` and `grow_index`, `finish_growth`'s `CAS` on
`PREV_IDX`, and index ids freed and made again (the allocator itself is
sequentially consistent here and gives the lowest free id, so a freed index
is reused at once).  A call that reads or writes an index freed, or freed and
made again, since it read the pointer is a fault.  Each descriptor is tagged
with the index's life, so a read of a descriptor from an earlier life is
also seen.

The claim checked is the one above `defer_index`: whether an ending call is
alone is decided by its own `AFS`, so a call that starts after it is
ordered after it, through the `AFS` (release) and the guard's `AFA`
(acquire), and reads `CURRENT_IDX` and `PREV_IDX` as moved past every index
on the list.

```bash
quint verify map_defer_wm.qnt --main mdw_grow_get --backend tlc --invariant safety
```

| module                | setup                                               | states | result |
|-----------------------|-----------------------------------------------------|--------|--------|
| `mdw_grow_get`        | a process grows twice (reusing the first index), another gets twice | 5.9M | passes |
| `mdw_grow_grow`       | two processes each grow, then get                   | 13.5M  | passes |
| `mdw_grow_get_plain`  | as `mdw_grow_get`, index pointers and descriptors read with plain loads | 4.8M | passes |
| `mdw_3`               | one process grows twice, two get                    | >8.7M  | no violation; stopped at depth 40, 1.7M queued |
| `mdw_grow_get_load`   | alone decided by a separate load of `ACCESSORS`     | 8.4k   | fails: a call uses a freed index |
| `mdw_grow_grow_early` | `defer_index` before the `CAS` on `PREV_IDX`         | 366k   | fails: an index is freed twice |

`mdw_grow_get_load` fails only under weak memory: the ending call takes
the list and loads `ACCESSORS` while a starting call adds to it and loads
`PREV_IDX`, and each can miss the other's write (the store-buffering
pattern of `extent_wm.qnt`).  Reading the count with the `AFS` is what
the code does and what makes it hold.  `mdw_grow_get_plain` shows the guard's
`AFA` alone orders the index reads; the `ALOAD`s are not needed for this.

Not modelled: the deferred list's walk after a process has died inside a
call (it then never frees), the buckets inside an index, and the allocator.

### Change notification under weak memory

`map_notify_wm.qnt` checks `shr_map_changes`, `shr_map_wait`, `shr_map_mark`
and the feed loop documented above `shr_map_mark`, on the memory model of
`map_defer_wm.qnt`. Writers guard the call and draw a token, publish the
entry with a `DWCAS`, bump the change count (and, if a waiter set the asleep
bit, clear it and wake every sleeper), then end the call: read `ID_CNTR`,
`AFS` the count of calls in progress, and if that showed the call alone,
raise the token mark. The reader loops: read the change count and the mark,
scan (a guarded call reading every entry word) for tokens at or above the
previous mark, then wait: if the count is unchanged, set the asleep bit with
a `CAS` and sleep in the kernel only if the word still holds that value.

- `noLostWake`: a sleeper waits on the count as it is now, unless a writer
  that saw the asleep bit is about to wake it
- `noMiss`: at quiescence, with the reader asleep, the value each entry holds
  was returned by one of its scans

The mark is needed because a writer draws its token before it publishes: a
reader that used `ID_CNTR` as its mark skips a token drawn before the read
and published after the scan passed it. The harness shows the same miss in
the C (`shrmap_harness -w` with `ID_CNTR` as the mark fails in about 2 runs
in 5).

`WEAK = false` makes every load read the latest write; the variants fail
without weak memory, and their counterexamples are then found quickly.

| module                | setup                                               | states | result |
|-----------------------|-----------------------------------------------------|--------|--------|
| `mnw_put2`            | one writer writes its entry twice, against the reader | 166k | passes |
| `mnw_two_sc`          | two writers, one write each, sequential consistency | 85k    | passes |
| `mnw_two`             | two writers under weak memory                       | >41M   | no violation; stopped at depth 39, 4.4M queued |
| `mnw_put2_note_first` | the count bumped before the entry is published      |        | fails `noMiss` |
| `mnw_put2_idc`        | the reader uses `ID_CNTR` as its mark               |        | fails `noMiss` |
| `mnw_two_late`        | the ending call reads `ID_CNTR` after its `AFS`     |        | fails `noMiss` |

Witnesses `neverRaised`, `neverSlept` and `neverWoken` are violated in
`mnw_put2`: the mark rises, the reader sleeps, and a writer wakes it.

To keep the two-writer configuration small, a writer's guard and token
draw are one step (a writer that holds the guard but has not drawn only
makes other calls less often alone), and the reader starts in its loop.

Not modelled: timeouts, `shr_map_wake` (a bump with no entry behind it), a
waiter's extent count, more than one reader, and buckets: each writer has
its own entry word, and a scan reads every entry word once.

## Skiplist (proposed protocol)

`shared_skiplist.qnt` is a design model for a lock-free skiplist in shared
memory, written before any C. `src/shared_skiplist.c` implements it, and repeats
the rules above its private functions. The rules
(S1 to S7 for the structure, V1 to V4 for values and `put`, K1 and K2 for
keys) are listed at the top of the file. In short:

- nodes are type-stable: a freed tower goes back to a pool for its height and
  is reused only as a tower of that height, never handed to the data
  allocator, as queue nodes are through `FREE_HEAD`
- a link is a double word (successor slot + mark bit, stamp); every write of
  a link takes a new stamp from `ID_CNTR`, including the resets when a node
  is reused, and every CAS and validation compares the whole double word
- a marked link is frozen; a removed node is unlinked by marking its levels
  top down
- a node's key and value are in a separate pair named by the node's value
  word (pair + dead flag, token), as the map's entries name pairs. `put`
  makes a new pair with the same key, replaces the value word with one DWCAS
  and frees the old pair at once; `remove` sets the dead flag with one
  DWCAS, and that is the removal (V1). After reading the value word, an
  operation re-reads the node's token, since the node may have been reused
  (V2). `get` copies the pair, then re-reads the value word, the map's rule
  R4 (V3). An add or put that meets a dead node helps mark it and searches
  again, so it never inserts beside it (V4)
- the node holds a short key prefix, fixed for its incarnation, and a
  search compares prefixes first, as the map compares its hash tag; only
  equal prefixes make it read the pair. It reads the value word, the key in
  the pair, and the value word again, reading again if the word changed,
  and acts on no comparison before that (K1). A node's pair is freed with
  the node, not when it dies, since searches still read the keys of dead
  nodes to pass them (K2)
- nodes come from one free list per tower height
- a search re-reads pred's link and pred's token after reading curr, and
  restarts from the head on any difference; it unlinks marked nodes it meets
- an inserter links level 0, then the upper levels, and searches again if its
  node was marked meanwhile; a count of 2 (inserter, remover) decides who
  frees the node; both final searches look for the node, not the key

A ghost map `spec` is updated at the level 0 insert, the value word replace
and the value word death. `safety` is:

| invariant     | meaning                                                         |
|---------------|-----------------------------------------------------------------|
| `noFault`     | every get / add / remove result was true of `spec` during the call; no double free of a node or block |
| `noCycle`     | every level ends at NIL                                         |
| `noDangling`  | no level reaches a free node, or a node too short for it        |
| `sorted`      | keys never fall along a level; two nodes of one key are never both live |
| `matchesSpec` | the live nodes at level 0, with their blocks' values, are exactly `spec` |
| `towersOk`    | a live node on an upper level is also on level 0                |
| `noLeak`      | at quiescence every node in use is on level 0, no level links a removed node, and the blocks in use are exactly theirs |

```bash
quint verify shared_skiplist_configs.qnt --main sl_adjacent --backend tlc --invariant safety
quint verify shared_skiplist_variants.qnt --main sl_no_seek --backend tlc --invariant safety
quint verify shared_skiplist_evict.qnt --main sl_evict_low --backend tlc --invariant safety
```

The model is alone in `shared_skiplist.qnt`; its configurations, the
variants with a rule removed, eviction and the node pools are in
`shared_skiplist_configs.qnt` and `shared_skiplist_configs2.qnt`,
`shared_skiplist_variants.qnt`, `shared_skiplist_evict.qnt` and
`shared_skiplist_pool.qnt`, for the reason given below for the weak-memory
model.

Configurations, checked exhaustively with TLC (keys start at 1):

| module             | setup                                                         | states |
|--------------------|---------------------------------------------------------------|--------|
| `sl_add_add`       | two adds of one key (heights 2 and 1) against a get           | 565k   |
| `sl_add_remove`    | an add of a 2-level node against its remove: the upper level race | 17k |
| `sl_recycle`       | a removed node reused for a key between pred and succ while an add holds it as pred | 16k |
| `sl_recycle_get`   | a get holds a node while it is removed and reused in the same place | 7k |
| `sl_reuse_pred`    | a remove descends from a pred that is removed and reused meanwhile | 56k |
| `sl_remove_remove` | two removes of one key, helping unlinks at two levels         | 3.6M   |
| `sl_adjacent`      | adjacent removes and an insert between them (towers 2, 1, 1)  | 27.9M  |
| `sl_readd`         | remove and re-add of a 2-level key against another add of it  | 315k   |
| `sl_put_remove`    | a put of a present key against its remove and a get           | 9k     |
| `sl_put_put`       | two puts of an absent key: one inserts, the other loses the insert and replaces; a get | 208k |
| `sl_value_reuse`   | a get copies a pair while puts free it and fill it again (the map's `map_reuse`) | 2k |
| `sl_put_reused`    | a put holds a node that is removed and reused for another key | 40k    |
| `sl_put_dead`      | an add and a put meet a 2-level node being removed, and help  | 67k    |
| `sl_pair_reuse`    | an add of 13 reads node 11's key while puts replace its pair and refill the freed pair with key 14 | 6k |
| `sl_pair_dead`     | a get of 12 passes node 11 after it dies, while a put of 13 takes a free pair | 157k |

These configurations use `PDIV = 1`: every key is its own prefix, so a
search reads a pair only for equal keys. `sl_pair_reuse` and `sl_pair_dead`
use `PDIV = 10`, as do `sl_readd_pairs`, `sl_add_remove_pairs`,
`sl_recycle_get_pairs`, `sl_reuse_pred_pairs`, `sl_put_dead_pairs` and
`sl_put_put_pairs` (the same setups with one shared prefix, so every
comparison reads a pair); all of these pass, the largest at 315k states.

`sl_adjacent_large` (every tower 2 levels) is too large to finish: more
than 40M states without a violation, the queue still growing. Use bounded
runs only.

Each rule removed in turn:

| module                | rule removed                               | result |
|-----------------------|--------------------------------------------|--------|
| `sl_no_gen`           | S1 stamp every link write                  | fails `matchesSpec`: an insert is lost (the owner-token ABA) |
| `sl_no_gen_pred`      | S1, with a pred reused between pred and succ | fails `matchesSpec`: an insert is lost |
| `sl_no_validate_link` | S3 re-read pred's link                     | fails `noFault`: a get returns a value the key never had |
| `sl_no_validate_tok`  | S3 re-read pred's token                    | fails `noFault`: a present key reported absent |
| `sl_no_seek`          | S7 cleanup searches seek the node          | fails `noDangling`: level 1 reaches a freed node |
| `sl_no_cleanup`       | S5 inserter searches again if marked       | fails `noDangling`: level 1 reaches a freed node |
| `sl_no_count`         | S6 count of 2 decides who frees            | fails `noDangling`: level 1 reaches a freed node |
| `sl_no_death`         | V1 death in the value word (the level 0 mark is the removal instead) | fails `noFault`: a put replaces the value of a removed node and frees its pair a second time |
| `sl_no_inc`           | V2 re-read the token after the value word  | fails `matchesSpec`: a put of key 1 replaces the value of the node reused for key 2 |
| `sl_no_validate_value`| V3 re-read the value word after the copy   | fails `noFault`: a get returns a value the key never had |
| `sl_no_validate_key`  | K1 re-read the value word after reading the key | fails `sorted`: an add reads key 14 from node 11's freed pair and inserts 13 before 11 |
| `sl_pair_at_death`    | K2 free the pair with the node             | fails `noFault`: a get reads key 13 from dead node 11's reused pair, stops there, and reports the present key 12 absent |

Crashes. A process in `CRASHABLE` can die at any point inside a call: it
takes no further step, what it wrote stays, and what it held is never given
back. `noLeak` then allows, at quiescence, only what a dead process held:
the node it was inserting or removing (its share of the count, S6), that
node's pair, and the pair it had filled for an add or put; with
`CRASHABLE = Set()` it is exact, as before. Every other part of `safety`
must hold in every state, for the processes still running.

| module                   | setup (crashable processes)                               | states |
|--------------------------|-----------------------------------------------------------|--------|
| `sl_crash_add_remove`    | an add of a 2-level node against its remove and a get (both) | 40k |
| `sl_crash_remove`        | a remove of a 2-level key, then another process adds, reads and removes the key (the first remove) | 171k |
| `sl_crash_put_put`       | two puts of an absent key and a get (both puts)           | 387k   |
| `sl_crash_readd`         | remove and re-add of a 2-level key against another add (the first) | 469k |
| `sl_crash_remove_remove` | two removes of one 2-level key and a get of the next (both removes) | 9.0M |

All pass. The leak is real: `neverCrashLeak` is violated in `sl_crash_remove`.
So a crash costs at most one node and one pair per process (an inserter's
new pair is its node's pair) and never corrupts the list. Nor does it block
another process: `progress` (below) holds in every crash configuration.
What a crash can leave:

- an inserter that dies keeps its share, so its node and pair are never
  freed, even after another process removes the key. A tower left half
  linked is still a valid skiplist.
- a remover that dies after setting the dead flag leaves the node dead,
  perhaps unmarked and linked. Gets and removes report the key absent and
  step past it. Only an add or put of that key helps unlink it (V4); until
  one comes, the dead node stays in every search path that reaches it. Its
  node and pair are never freed.
- an add or put that dies before publishing leaks its new pair and node.

Crashes are also checked under weak memory; see the weak-memory section.

Eviction (`shared_skiplist_evict.qnt`). With a size limit, `EVICT` names
the end given up when an add or put cannot allocate: `"low"` (the smallest
key, for a max-queue) or `"high"` (the largest, for a min-queue); `"none"`
returns `SH_ERR_NOMEM`. Rules E1 to E3 are at the top of
`shared_skiplist.qnt`:

- E1: the victim is the live node at that end, the first node at level 0,
  or the level 0 pred of a search past every key. It is removed as `remove`
  does (V2 token check, V1 dead flag, marking, cleanup); a dead victim is
  helped and the search made again. So an eviction is a pop that drops the
  pair, and the same steps give `pop_min` / `pop_max`.
- E2: the evicting thread takes what its release freed before any other
  thread can, as the map does, and takes the node whatever its height; if
  its release did not free the node (the victim's inserter still holds a
  share), the call returns `SH_ERR_NOMEM`.
- E3, admission (`ADMIT`): a key worse than the victim is refused rather
  than evicting a better one, so a full skiplist keeps the best keys.

`safety` adds two checks: the evicted key was at the evicted end of `spec`
at some moment during the call, and a refused key was worse than the end at
some moment. Not "at the moment it was killed": an insert beyond the end can
land between the evictor finding the victim and killing it, and
`neverLateEvict` is violated, as in most lock-free skiplist priority queues.

| module            | setup                                                       | states |
|-------------------|-------------------------------------------------------------|--------|
| `sl_evict_low`    | an add of 4 and an add of 1 against one free slot; a get of the first victim | 41k |
| `sl_evict_high`   | the mirror, evicting the largest key                        | 38k    |
| `sl_evict_two`    | two adds evict from a full list at once                     | 256k   |
| `sl_evict_dead`   | the victim is killed by a remove meanwhile: help, then the next | 101k |
| `sl_evict_height` | the only node freed is 2 levels high; a 1-level add takes it | 166k  |
| `sl_evict_put`    | puts of a present and a new key in a full list need pairs   | 216k   |
| `sl_evict_admit`  | an add worse than every key is refused, a better one evicts | 15k    |
| `sl_evict_no_inc` | V2 removed                                                  | fails `noFault`: a value the key never had |

Range scans (`shared_skiplist_scan.qnt`). `scan(lo, hi)` is a search for
`lo` that goes on along level 0: at each node it checks the token (V2),
skips a dead node, copies the pair and re-reads the value word (V3), and
continues the search from that node, seeking a key above the last one
returned, so every hop is validated as a search's is. One new rule:

- R1: a scan that must restart restarts from the head seeking a key above
  the last one returned, never from `lo`.

The guarantee is weak consistency, not a snapshot, and `safety` checks it:
keys strictly increasing and in range; each pair present with that value at
some moment during the scan; every key in range that was present for the
whole scan returned. A key added or removed meanwhile may or may not be.
(A scratch copy of the model whose scan skips one key after each it returns
fails the last check, so the check is not vacuous.)

| module                     | setup                                              | states |
|----------------------------|----------------------------------------------------|--------|
| `sl_scan_change`           | a scan of every key while 2 is added and 3 removed  | 100k  |
| `sl_scan_reuse`            | the node a scan stands on is removed and reused for a key ahead of it | 27k |
| `sl_scan_put`              | puts replace both pairs under the scan, one taking the pair the other freed | 3k |
| `sl_scan_range`            | a scan of [2, 3] while 1 and 4 are removed and 2 replaced | 40k |
| `sl_scan_reuse_pairs`      | `sl_scan_reuse` with one shared prefix              | 39k    |
| `sl_scan_no_resume`        | R1 removed                                          | fails `noFault`: a key returned twice |
| `sl_scan_no_validate_link` | S3a removed, on the reuse setup                     | fails `noFault`: a value the key never had |

Crashes together with eviction and scans (`sl_crash_*` in
`shared_skiplist_evict.qnt` and `shared_skiplist_scan.qnt`):

| module                | setup                                                        | states |
|-----------------------|--------------------------------------------------------------|--------|
| `sl_crash_evict`      | an evictor may die at any point, e.g. after killing its victim and before unlinking it; another add then evicts | 8.2M |
| `sl_crash_evict_both` | two adds evict from a full list and either may die           | 632k   |
| `sl_crash_evict_held` | the inserter of 1 may die still holding its share of the node; adds then evict 1 | 1.1M |
| `sl_crash_scan`       | a scan while a remover and re-adder may die                  | 60k    |
| `sl_crash_scan_evict` | a scan of a full list while an evicting add may die; the scanner may die too | 439k |

All pass. An evictor that dies after killing its victim leaves it linked
and dead. The next evictor finds it at the end, helps mark it (V4), its
search unlinks it, and it evicts the next node. What the dead evictor held
(the victim, its own new pair) is lost, as for any crash: at most one node
and one pair per process.

A crashed inserter's share has a narrower cost than feared. Evicting its
node kills and unlinks it, but the release does not free it, so that one
call returns `SH_ERR_NOMEM` (`neverNomem` is violated in
`sl_crash_evict_held`). The node is then no longer in the list, so the
next eviction takes the next key and succeeds: each held node costs one
failed call, not a full skiplist that refuses every insert. A live
inserter between publishing and releasing (S5 to S6) causes the same
failure, once, briefly. E2 could evict again rather than fail, a bounded
number of times.

A scan holds no share, so its crash leaves nothing, and a scan running
beside a crash still returns every key present throughout.

Under weak memory, eviction and scans are checked with one crashable
process (see the next section).

Both eviction and scans are checked under weak memory too; see the next
section.

Writing the model found three defects in the design as first proposed:

- the first design put the token of the link's OWNER in the high word.
  A get holding (head -> node 0) with node 0 marked could see node 0 freed,
  reused for another key and inserted after the head again; the head link
  was then the same double word, and the get's stale unlink CAS removed the
  new key (`sl_recycle_get`). Stamping every write (S1) fixes it.
- a dead node and a live node of the same key can both be linked, and an
  inserter can link its new node in front of the dead one. A cleanup
  search that stopped at the first node with the key left the dead node
  linked, to be freed (`sl_readd`). S7 fixes it.
- a search that descends from pred reads pred's lower link; if pred was
  reused in between, the read and the re-read both see the new
  incarnation and agree, and a present key is reported absent
  (`sl_reuse_pred`). Re-reading pred's token (S3), also when the link read
  is NIL, fixes it. Random simulation did not find this; TLC did, in what
  is now `sl_adjacent_large`.

The model also fixes two requirements for the C. Every CAS builds its
expected word with the mark bit clear, since a search may validate a pred
whose link is already marked. And a search that reads a marked link from its
pred restarts from the head: without that, a search can end on a frozen
pred and an inserter retries for ever (each retry takes new stamps, so the
state space was unbounded).

Liveness. `progress` is lock-freedom for finite scripts:

```
temporal progress = weakFair(step, s) implies eventually(quiescent)
```

Fairness is asked of the system as a whole, never of one process, so any
process may be paused for ever or die (`CRASHABLE`) and the rest must still
finish. A process that waits for another fails it. Because the scripts are
finite, lock-freedom is the same as every execution ending: TLC fails
`progress` on a cycle of steps, or on a state where every step still possible
changes nothing. An unbounded retry would instead show as a state space that
never ends, since every write takes a new stamp; every configuration's state
space is finite.

```bash
quint verify shared_skiplist_configs2.qnt --main sl_crash_remove --backend tlc --temporal progress
```

All 75 configurations pass, in this model and in `shared_skiplist_wm.qnt`: 26 in
the two configuration files (all but `sl_adjacent_large`, which does not
finish; `sl_adjacent` is the largest, 31.0M states, 67 minutes), 10 in
`shared_skiplist_evict.qnt` and 7 in `shared_skiplist_scan.qnt` (all but the
variants), and 14, 7 and 11 in the weak-memory configuration, eviction and crash files
(`wsl_crash_reuse_pred`, 26.3M states). The crash configurations show that a
crash never stops the others. The check can fail: a scratch copy in which a get
that meets a dead node searches again until the node is unlinked, rather than
stepping past it, fails `progress` in `sl_crash_remove` with a cycle, since the
remover that died will never unlink it.

`progress` holds for any scheduling but says nothing about a single call: a
search restarts on any change, so a call can starve while others keep
finishing. Lock-free, not wait-free. Under weak memory the model lets a load
return any value no older than the process's view, with no promise that a new
store becomes visible; `progress` passes without one, so no step relies on a
store eventually becoming visible.

Limits of this model:

- 2 levels, at most 3 processes and 3 pool nodes
- sequentially consistent (see `shared_skiplist_wm.qnt` for ARM)
- no vector values; keys are
  integers, the prefix is `key / PDIV`; a pair holds one key word and one
  value word, and reading either is one step
- the node pools are modelled only as the stacks of `free_data_slots` (see
  Node pools below), not `realloc_pooled_mem`, which zeroes the whole block
  on reuse: a reused node must be written field by field in the order the
  weak-memory model needs, not cleared with `memset`
- with `POOLS = "ghost"` (every configuration but those in
  `shared_skiplist_pool.qnt`) the allocation of a node is one step, and a remover that loses a race may
  mark an upper level of a node that has since been reused (that node only
  loses the index level; this is allowed, not checked as a fault)
- liveness is lock-freedom only (`progress`), on the same small
  configurations; starvation of one call is not ruled out

### Node pools

With `POOLS = "stack"` each tower height has a free list built as
`free_data_slots` and `lookup_freed_data` in `shared_int.c` build it: a
Treiber stack whose head is a double word (top, counter). A free node holds
the next node and the counter it was pushed with in two allocator words
(`fnx`, `fcn`). A push writes them and then moves the head with a DWCAS that
adds 1 to the counter; it is one step here, since the node is private to the
pusher until the DWCAS. A pop is three steps, as in C: read the head, read
the top's next, then DWCAS the head from (top, counter) to (next, counter).
Between the second and third steps another process may pop the top, pop
more, and push the top back: the ABA that the counter is there to catch. An
evictor keeps the node it freed (E2) rather than pushing it. With
`POOLS = "ghost"` (every other file) a node is taken from a set in one step,
as before.

`poolOk`, part of `safety`, says each stack holds exactly the free nodes of
its height, once each, and a pop that returns a node in use is a fault.
`ALIAS` puts the allocator words on top of a node's own words, as freeing a
block in `shared_int.c` does with its first two: `"link"` on level 0's link
and its stamp, `"vword"` on the value word.

`shared_skiplist_pool.qnt`, checked with TLC:

| module                | setup                                                        | states |
|-----------------------|--------------------------------------------------------------|--------|
| `sl_pool_aba`         | an add pops while another process pops the top and the next and pushes the top back | 422k |
| `sl_pool_free_read`   | a get and an add hold node 0 while it is removed and pushed  | 5.4k   |
| `sl_pool_heights`     | two pools: adds of each height while a remove frees a 2-level node | 8.0M |
| `sl_pool_crash`       | `sl_pool_aba` with the second process crashable              | 669k   |
| `sl_pool_recycle_get`, `_recycle`, `_reuse_pred`, `_add_remove`, `_readd`, `_put_reused`, `_crash_remove`, `_evict_low`, `_evict_two`, `_evict_put`, `_crash_evict`, `_scan_reuse` | the configurations of those names, with stacks | 7.8k to 8.2M |

All pass. The variants:

| module                | change                                       | result |
|-----------------------|----------------------------------------------|--------|
| `sl_pool_no_gen`      | the pop compares the top only, not the counter | fails `poolOk` (ABA: a node is on the stack and in use) |
| `sl_pool_alias_vword` | the free list in the value word              | fails: a get returns a value the key never had |
| `sl_pool_alias_link`  | the free list in level 0's link and stamp    | passes |

The link alias passing is not a reason to allow it. A search trusts a link
only after re-reading pred's link (S3a), and a node is unlinked before it is
freed, so a link read from a free node is always rejected. It is caught
only because the counter written over the stamp differs from the stamp the
link had; a counter that happens to equal an old stamp would let it
through, and the small configurations cannot show that. The rule stays: the
allocator words must not overlap a node's links, token or value word.

Writing this also found a hole in the model. Free value blocks held 0,
which is also the value meaning "absent", so a get that read a freed block
could not be told from a correct miss; that hid the value-word alias. Free
blocks now hold a value no key is ever given, in both skiplist models, and
every configuration and variant was checked again (the configurations,
eviction and scans pass; the variants fail as before). The configurations
then no longer translated in one file, which is why they are now two.

## Skiplist under weak memory (ARM)

`shared_skiplist_wm.qnt` is the proposed skiplist protocol, `put` and keys
in pairs included, on the memory model of `weak_mem.qnt` and
`shared_map_wm.qnt`. Every word is its own location: a node's token, key
prefix and count, the two words of its value word (pair + dead flag, token),
the two words of each link (successor + mark, stamp), and the key and the
value in each pair. A double word
is read by two loads, low word first, and can be torn. A load may return an
older value. Reusing a node, and filling a value block, are runs of plain
stores, which a reader can see any prefix of.

The proposal is the map's: every load of skiplist state is an ordered load
(`ALOAD`). Read sites:

| site    | loads                                                       |
|---------|-------------------------------------------------------------|
| `link`  | a search reading pred's link and curr's link                |
| `node`  | a search reading curr's token and key prefix                |
| `valid` | the S3 re-reads of pred's link and pred's token             |
| `own`   | an inserter reading its own level 0 mark (S5)               |
| `vword` | reading the found node's value word, the V2 token re-read, and get's V3 re-read |
| `copy`  | get copying the value block                                 |
| `help`  | V4: reading a dead node's link and token before marking it  |
| `pkey`  | K1: with equal prefixes, curr's value word, the key in its pair, and the value word again |

```bash
quint verify shared_skiplist_wm_configs.qnt --main wsl_put_dead --backend tlc --invariant safety
quint verify shared_skiplist_wm_variants.qnt --main wsl_recycle_get_lo_first --backend tlc --invariant safety
```

The model is alone in `shared_skiplist_wm.qnt`. Its configurations are in
`shared_skiplist_wm_configs.qnt`, and the variants with a requirement removed
in `shared_skiplist_wm_variants.qnt` and (put, values and pairs)
`shared_skiplist_wm_put_variants.qnt`. Eviction and scans have their
configurations in `shared_skiplist_wm_evict.qnt` and their variants in
`shared_skiplist_wm_evict_variants.qnt` and `shared_skiplist_wm_scan_variants.qnt`.
Crashes are in `shared_skiplist_wm_crash.qnt`.
When Quint translates for TLC it builds every instance of the model, the
imported file's included, in one string, and past some number of instances
that fails. The number falls as the model grows: 48 failed and 40 worked
before eviction and scans were added, and 37 failed after. Then
`quint compile` reports `RangeError: Invalid string length`, and `quint
verify` prints nothing after starting its server and exits 0. A run that reports no state count has not
checked anything.

Ordered loads are not enough. The model found two more requirements.

**Full fences around S5.** S5 is a store-buffering pattern: the inserter
links an upper level and then reads its own level 0 mark, while the remover
marks level 0 and then its cleanup search reads the links into the node. If
both reads return the old value, the inserter skips its cleanup, the
remover's search misses the late link, and the node is freed while still
linked at level 1. An acquire-release CAS followed by an acquire load
allows this in C11 and in this model. It needs a full fence on each side
(`FENCES`): `ins` between the inserter's last link CAS and its mark check,
`rem` between the remover's last level mark and its cleanup search. In C
that is `__atomic_thread_fence( __ATOMIC_SEQ_CST )` (DMB ISH on ARM, MFENCE
on x86; x86 hardware already orders this after a locked instruction, but the
compiler need not).

**High word first when a node is reused** (`STORE_HI_FIRST`). Reusing a
node writes each double word's high word (token or stamp) before its low
word. Readers read the low word first, so one that sees a new low word also
sees the new high word. Written the other way, get's V3 re-read can pair a
new low word with the old token. If a node and its value block were both
reused, the new value word's low word has the same bits as the old one, so
the re-read matches and the get returns the new key's value for the old key
(`wsl_recycle_get_lo_first`). The links are already covered by the token
re-read of S3; they follow the same order so the rule is one rule.

This rule, and S3's "token first", rely on a reuse's stores becoming visible
in program order. The model assumes that (it has no promises), but ARM does
not order plain stores to different addresses. In C the reuse stores must
be release stores (`__atomic_store_n( p, v, __ATOMIC_RELEASE )`, STLR on
ARM, a plain MOV on x86), or have `__atomic_thread_fence( __ATOMIC_RELEASE )`
(DMB ISH) between them.

With every load ordered, both fences and high words first, `safety` holds:

| module            | setup                                                       | states |
|-------------------|-------------------------------------------------------------|--------|
| `wsl_recycle_get` | a get holds a node while it is removed and reused in place  | 84k    |
| `wsl_recycle`     | a node reused between pred and succ while an add holds it   | 221k   |
| `wsl_reuse_pred`  | a remove descends from a pred that is removed and reused    | 2.8M   |
| `wsl_add_remove`  | an add of a 2-level node against its remove                 | 157k   |
| `wsl_put_remove`  | a put of a present key against its remove and a get         | 69k    |
| `wsl_put_put`     | two puts of an absent key, and a get                        | 2.6M   |
| `wsl_value_reuse` | a get copies a pair while puts free it and fill it again    | 12k    |
| `wsl_put_reused`  | a put holds a node that is removed and reused for another key | 391k |
| `wsl_put_dead`    | an add and a put meet a 2-level node being removed, and help | 925k  |
| `wsl_pair_reuse`  | an add of 13 reads node 11's key while puts replace its pair and refill it with key 14 | 26k |
| `wsl_pair_dead`   | a get of 12 passes dead node 11 while a put of 13 takes a free pair | 10.4M |
| `wsl_recycle_get_pairs` | `wsl_recycle_get` with one shared prefix              | 106k   |
| `wsl_reuse_pred_pairs`  | `wsl_reuse_pred` with one shared prefix               | 7.0M   |
| `wsl_put_reused_pairs`  | `wsl_put_reused` with one shared prefix               | 457k   |

The first nine use `PDIV = 1` (every key its own prefix); the last five use
`PDIV = 10`, so every comparison reads a pair.

Each requirement removed:

| module                     | removed                         | result |
|----------------------------|---------------------------------|--------|
| `wsl_add_remove_nofence`   | both fences                     | fails `noDangling`: level 1 reaches a freed node |
| `wsl_add_remove_ins_only`  | the `rem` fence                 | fails `noDangling` |
| `wsl_add_remove_rem_only`  | the `ins` fence                 | fails `noDangling` |
| `wsl_recycle_get_lo_first` | high word first                 | fails `noFault`: a get returns a value the key never had |
| `wsl_recycle_get_plain`    | every load ordered (all plain)  | fails `safety` |

With one read site plain and the rest ordered (`wsl_<setup>_p_<site>`):

| site    | result |
|---------|--------|
| `link`  | fails in `recycle_get` and `reuse_pred` (`safety`) |
| `node`  | fails in `recycle_get` (a value the key never had) and `reuse_pred` (`noFault`: a present key reported absent) |
| `valid` | fails in `reuse_pred` (a present key reported absent); holds in `recycle_get` and `add_remove` |
| `vword` | fails in `put_reused` (`matchesSpec`: a put of key 1 replaces the value of the node reused for key 2) |
| `copy`  | fails in `value_reuse` (`noFault`: a value the key never had) |
| `own`   | holds in `recycle_get`, `reuse_pred` and `add_remove` |
| `help`  | holds in `put_dead` |
| `pkey`  | fails in `pair_reuse` (`safety`), `pair_dead` (a present key reported absent) and `recycle_get_pairs` (a value the key never had); holds in `reuse_pred_pairs` (40.5M states) and `put_reused_pairs` |

So `link`, `node`, `valid`, `vword`, `copy` and `pkey` must be ordered. A plain copy
fails because a plain load does not order the loads after it. The copy can
read the block's new contents while the V3 re-read still sees the old
value word. The map has the same requirement and meets it with
`ORDER_READS()` after the `memcpy`. `own` may be plain only because the
`ins` fence just before it already makes it at least as new as the
inserter's own link CAS. `help` may be plain because what it reads is
checked again by the DWCAS that marks the level.

Eviction and scans, as in `shared_skiplist.qnt` (E1, E2, R1; admission is
left out, as its key read is the K1 read already checked), with every load
ordered:

| module                 | setup                                                   | states |
|------------------------|---------------------------------------------------------|--------|
| `wsl_evict_low`        | an add of 3 evicts 1 and reuses its node and pair while a get of 1 reads them | 64k |
| `wsl_evict_high`       | the mirror, evicting 3                                  | 65k    |
| `wsl_evict_scan`       | a scan while an add of 3 evicts 1 and reuses its node   | 138k   |
| `wsl_evict_dead`       | the victim is removed meanwhile: help, then evict the next | 139k |
| `wsl_scan_reuse`       | the node a scan stands on is removed and reused for a key ahead of it | 280k |
| `wsl_scan_put`         | puts replace pairs under a scan, one taking the pair the other freed | 22k |
| `wsl_scan_reuse_pairs` | `wsl_scan_reuse` with one shared prefix                 | 541k   |

A scan's copy reads the key from the pair as well as the value, under the
same V3 re-read, so a key known only by its prefix is checked against the
range on the copy. With one read site plain:

| site    | eviction | scans |
|---------|----------|-------|
| `link`  | fails in `evict_dead` (`safety`); holds in `evict_low`, `evict_high`, `evict_scan` | holds in `scan_reuse`, `scan_put`, `scan_reuse_pairs` |
| `node`  | fails in `evict_low`, `evict_high`, `evict_dead`, `evict_scan` (a value the key never had) | fails in `scan_reuse`, `scan_reuse_pairs`; holds in `scan_put` |
| `valid` | holds in all four | holds in all three |
| `vword` | fails in all four | fails in `scan_reuse`, `scan_reuse_pairs`; holds in `scan_put` |
| `copy`  | fails in `evict_low`, `evict_high`, `evict_scan`; holds in `evict_dead` | fails in all three |
| `help`  | holds in `evict_dead` | |
| `pkey`  | | fails in `scan_reuse_pairs` (a scan misses a key present throughout) |

Eviction and scans add no requirement: every site they depend on is one the
other operations already need, and `own` and `help` stay optional. The
earlier 33 variants give the same results on the extended model.

Crashes (`shared_skiplist_wm_crash.qnt`). A process in `CRASHABLE` dies as in
`shared_skiplist.qnt`, with `noLeak` relaxed the same way. Under weak memory a
crash can also stop a process part way through reusing a node, so the model
makes those stores one per step for a crashable process (they are plain
stores in C, ordered later by the `ins` fence). A reader can then find a node
whose header is half rewritten and which no fence will ever publish. One
process is crashable in each configuration: with two, `wsl_crash_put_reused`
passed 360M states without finishing. Two crashing at once are checked only
under sequential consistency.

| module                        | setup (crashable process)                               | states |
|-------------------------------|---------------------------------------------------------|--------|
| `wsl_crash_recycle_get`       | remove 1 and re-add as 2 in its node, against gets of 1 and 2 (the remover) | 148k |
| `wsl_crash_recycle_get_pairs` | the same with one shared prefix                         | 186k   |
| `wsl_crash_add_remove`        | an add of a 2-level node against its remove (the add)   | 271k   |
| `wsl_crash_put_reused`        | `wsl_put_reused` (the remover and re-adder)             | 7.7M   |
| `wsl_crash_reuse_pred`        | `wsl_reuse_pred` (the remover and re-adder)             | 26.3M  |
| `wsl_crash_put_dead`          | the remover may die after the dead flag; an add and a put help (the remover) | 1.5M |
| `wsl_crash_evict`             | an add of 3 evicts 1 and reuses its node, against a get of 1 (the evictor) | 118k |
| `wsl_crash_scan`              | a scan while a remove and re-add reuse a node ahead of it (the remover) | 496k |

All pass. The witnesses show the crashes are reached: `neverPartialReuse` is
violated in `wsl_crash_recycle_get` and `wsl_crash_evict` (a process dies with
a node half reused), and `neverCrashLeak` in `wsl_crash_recycle_get`. The two sites that may be plain stay so with
crashes: `wsl_crash_put_dead_p_help` (3.6M), `wsl_crash_add_remove_p_own`
(362k) and `wsl_crash_recycle_get_p_own` (155k) pass. Crashes add no
requirement under weak memory. With crashes in, the 14 configurations and the 7
for eviction and scans were run again and pass.

Writing this model also found a bug in the model itself: a remover that
found a level already marked by a helper did not take the helper's write
into its view, and its cleanup search then walked past the node as live. In
C, seeing the mark is an acquire load or a failed CAS, which does take it,
so the model now does too.

Limits are those of `shared_map_wm.qnt` (no promises, so stores take effect
in program order, see above; no load buffering; no compiler reordering; a
call starts with a current view) and of `shared_skiplist.qnt` (2 levels, 2
or 3 processes, no admission rule, at most one crashable process). The block allocator is a ghost set, and so
are the node pools except in `shared_skiplist_wm_pool.qnt` (below).

### Node pools under weak memory

`shared_skiplist_wm_pool.qnt` runs the stacks of `shared_skiplist.qnt`'s
Node pools section on this memory model. The head and the counter are two
locations, written together by the DWCAS, and a free node's next and counter
are two more. A pop reads the top, then the counter, then the top's next
with an address dependency on the top, then DWCAS; the read site is `"pool"`.
A push writes the node's next and counter and then DWCASes the head (a
release).

| module                        | setup                                                    | states |
|-------------------------------|----------------------------------------------------------|--------|
| `wsl_pool_aba`                | `sl_pool_aba`                                            | 17.0M  |
| `wsl_pool_free_read`          | `sl_pool_free_read`                                      | 64k    |
| `wsl_pool_crash`              | a remove (push) and an add (pop) that may die anywhere, against an add popping the same stack | 9.4M |
| `wsl_pool_recycle_get`, `_reuse_pred`, `_put_reused`, `_add_remove`, `_evict_low`, `_evict_dead`, `_scan_reuse`, `_crash_recycle_get`, `_crash_evict` | the configurations of those names, with stacks | 64k to 3.4M |

All pass. The variants:

| module                        | change                                       | states | result |
|-------------------------------|----------------------------------------------|--------|--------|
| `wsl_pool_no_gen`             | the pop compares the top only                | 2.2M   | fails `poolOk` |
| `wsl_pool_alias_vword`        | the free list in the value word              | 14k    | fails: a get returns a value the key never had |
| `wsl_pool_alias_link`         | the free list in level 0's link and stamp    | 65k    | passes |
| `wsl_pool_alias_link_recycle` | the same in `wsl_recycle_get`                | 91k    | passes |
| `wsl_pool_p_pool`             | `wsl_pool_aba` with the pop's loads plain    | 3.0M   | fails `poolOk` |
| `wsl_pool_or`                 | the same with `ORDER_READS()` after the head | 40.3M  | passes |
| `wsl_pool_or_recycle_get`     | `wsl_pool_recycle_get` with the same         | 87k    | passes |

`wsl_pool_crash` was first the ABA setup with a crashable process; that ran
past 170M states in 2.5 hours without ending, and was replaced by the
smaller setup above.

**The pop's loads must be ordered, and `lookup_freed_data` did not order
them.** That was a finding about the allocator in `shared_int.c`, used by
the queue and the map, not only about the skiplist. It
loaded the two words of a bucket head plainly and then read the next block
from `array[before.low]`, which was ordered after the top by its address
dependency, but not after the counter. `wsl_pool_p_pool`'s trace:

1. The pop reads the top of the head from an old message: node 0, pushed
   with counter 0, whose next was then node 1.
2. Other processes pop and push until the head is node 0 again, now with
   counter 3 and next node 2, and node 1 is in use.
3. The pop reads counter 3, the newest, and then node 0's next from the old
   message: node 1. Nothing orders that read after the counter.
4. The DWCAS finds (node 0, 3), as read, and succeeds: the head is now node
   1, a node in use.

The counter is meant to catch exactly this, but it is read from a later
head than the top, so it does not. With the loads ordered (the default in
the model, `wsl_pool_aba`) the pop is correct, and so it is with the loads
plain and `ORDER_READS()` after both words of the head, before the next is
read (`PLAIN = Set("pool_or")`): `wsl_pool_or`, the same race as
`wsl_pool_p_pool`, passes (40.3M states), and so does
`wsl_pool_or_recycle_get` (87k). That is the fix now in `shared_int.c`, in
both pops of a free list: `lookup_freed_data` and `pop_freed_class`. x86
keeps loads in order, so the hole was open only on ARM, which the queue's
Graviton builds target. `data_alloc.qnt`, which checks this code, is
sequentially consistent and cannot show it.

## Not modelled

- creating an object (`create_hidden_object`, `publish_object`): it is formatted
  under a hidden name by one process, and then `link()` gives it its own, which
  the system does for one creator only. Checked by test instead:
  `shrq_killtest` kills the creator of a queue, a map and a skiplist at
  hundreds of points each. Several creators at once, and an open or a destroy
  during a create, have no model and no permanent test
- the models are checked separately, not composed: in `shared_q.qnt`
  an item is just its id, and `shared_q.qnt` and `data_alloc.qnt` assume a
  fixed-size array
- reuse of a freed `extent_s` address by `malloc` (extent ids are unique)
- events, signals (except the arrival signal, in `queue_signal.qnt` and
  `queue_signal_wm.qnt`), timestamps, CoDel / expiry discard, vectors
- weak memory ordering, except in `weak_mem.qnt`, `shared_map_wm.qnt`,
  `split_alloc_wm.qnt`, `extent_wm.qnt`, `map_defer_wm.qnt`, `queue_reuse_wm.qnt`, `queue_head_wm.qnt`, `queue_head_empty_wm.qnt`, `queue_reserve_wm.qnt`, `queue_crash_wm.qnt`, `queue_signal_wm.qnt` and the skiplist's `_wm` files: `data_alloc.qnt`,
  `extent.qnt` and the others are sequentially consistent
- liveness (lock-freedom), except in the skiplist models (`progress`); elsewhere only safety invariants are checked

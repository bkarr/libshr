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
| `map_churn`        | remove+add, put, get on one key; slots are reused  | 85k    |
| `map_add_add`      | two adds of one key, a remove and a get            | 18k    |
| `map_reuse`        | a replace frees a pair that an add of another key reuses, against a get | 8k |
| `map_grow_get`     | growth against two gets                            | 17k    |
| `map_grow_put`     | growth against a replace of a key being moved      | 37k    |
| `map_grow_remove`  | growth against a remove of a key being moved       | 26k    |
| `map_grow_grow`    | two growers, so migration is helped                | 53k    |
| `map_grow_twice`   | two successive growths, one slot per bucket        | 150k   |
| `map_nomem`        | no table left to grow into                         | 1k     |
| `map_grow_3`       | two helpers and a remove of a moved key            | 23.7M  |
| `map_grow_3put`    | two helpers and a replace of a moved key           | 46.1M  |

Each rule removed in turn fails, which shows the model can see its absence:

| module              | rule removed                           | first failures            |
|---------------------|----------------------------------------|---------------------------|
| `map_no_freeze_put` | R5b freeze each slot before copying    | `matchesSpec`, `noDangling`, `noLeak`, double free |
| `map_done_first`    | R5c read destination word, then check done | `noDangling`, `matchesSpec`, `noLeak` |
| `map_no_validate`   | R3 re-read the bucket word on a hit    | `matchesSpec`, `noFault`  |
| `map_no_help`       | R6 migrate the old bucket first        | `noFault` (wrong get result) |
| `map_no_mismatch_check` | R4b re-read the slot after a key mismatch | `noFault` (present key reported absent) |

R4b was found while writing the C: the first version of the model had no
configuration in which a second key reused a freed pair, so the gap was
invisible. `map_reuse` is that configuration.

Three witnesses (`neverGrown`, `neverQuiet`, `neverWithdrawn`) are expected
to be violated; they confirm that growth completes, every call returns, and
the path where a late helper takes back an unpublished slot is reached.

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
| `map_evict_mem`    | an add evicts for memory, against two gets and a remove      | 98k    |
| `map_evict_two`    | two adds evict at once and may choose the same victim        | 490k   |
| `map_evict_claim`  | a remove frees a pair, one add claims a slot with it, another must evict | 456k |
| `map_evict_bucket` | E2: full bucket, no table to grow into, against a put and a get | 478k |
| `map_evict_grow`   | E1 while two adds grow the index                             | 57.3M  |

`map_evict_no_validate` (E3 off) fails `noFault`, `noDangling`,
`matchesSpec` and `noLeak`: the evictor takes the pair of an insert that has
claimed a slot but not yet published it, and one pair then has two owners.
The random simulator did not find this in 20,000 runs; TLC did.

The witness `neverEvicted` is violated in every eviction configuration.

Not modelled: the choice among candidates by size class, the sample size and
scan limit, splitting the evicted block, and the decision whether to grow.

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
| `wmap_churn`       | remove+add against a get, one key                | 2.7k   |
| `wmap_churn3`      | remove+add, put, get on one key                  | 15.3M  |
| `wmap_add_add`     | two adds of one key and a remove                 | 260k   |
| `wmap_reuse`       | a freed pair reused for another key, against a get | 110k |
| `wmap_grow_get`    | growth against two gets                          | 2.1M   |
| `wmap_grow_put`    | growth against a replace of a key being moved    | 11.3M  |
| `wmap_grow_remove` | growth against a remove of a key being moved     | 5.3M   |
| `wmap_grow_grow`   | two growers                                      | 9.3M   |
| `wmap_grow_3`      | two helpers and a remove of a moved key          | bounded: 24.7M, 25 min, not finished (run before R4b was added) |

Torn reads need no extra re-read: the version in the bucket word only grows
and tokens are never reused, so a torn value can neither validate nor match
a DWCAS.

The plain-load results below were run before R4b was added; R4b only adds
checks, so the failures stand, but the "holds" cells have not been re-run.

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

## Not modelled

- the models are checked separately, not composed: in `shared_q.qnt`
  an item is just its id, and `shared_q.qnt` and `data_alloc.qnt` assume a
  fixed-size array
- reuse of a freed `extent_s` address by `malloc` (extent ids are unique)
- events, signals, timestamps, CoDel / expiry discard, vectors
- weak memory ordering, except in `weak_mem.qnt`: the other models are
  sequentially consistent
- liveness (lock-freedom); only safety invariants are checked

# Changelog

What changes for programs that use libshr. The section of a version is the
text of its GitHub release (see `docs/RELEASING.md`). For versions up to
0.20.1 see the git history and "Changes to shared_q since 0.17.3" in
`README.md`.

## Unreleased

## 0.21.11 (2027-01-02)

Rebuild every program that uses libshr. The memory layout has not changed, so
existing queues, maps and skiplists still work, but a skiplist or a map that
the first two faults have damaged must be created again. A program that is not
rebuilt can still damage them for the others.

- **Fixed: `shr_sl_remove` could break a skiplist if its key was in the buffer
  that it returns the value in**, as the key that `shr_sl_next` gives is. The
  value was copied over the key before the node was unlinked by that key, so the
  node was freed while others still led to it. Later calls then did not return,
  or did not find keys that were there, in every program that uses the skiplist.
  One thread that walks a skiplist and removes what it finds was enough, if the
  keys have the same first 8 bytes.
- **Fixed: the same with a map could add a key twice, or not find it.** A call
  given a key in its own buffer, as `shr_map_scan` leaves it there, and that had
  to look again because another thread or process changed the value, then looked
  for something else. All calls of maps and skiplists may now be given a key that
  is in the buffer. They then need a little memory for a copy of it, and return
  `SH_ERR_NOMEM` if there is none; `shr_sl_remove` does not.
- **Fixed: two calls of `shr_q_event` at once could end the program** with a
  failed assertion in `insure_in_range`.
- **Fixed: a remove from a queue that had no memory for the item lost it** and
  returned `SH_OK` with a NULL value. It now returns `SH_ERR_NOMEM`, and the item
  stays on the queue. So it does if the memory of the item cannot be mapped, when
  the item was lost too and the queue reported as empty.
- **Fixed: creating a queue, map or skiplist ended the program with SIGBUS if
  `/dev/shm` was full.** It now returns `SH_ERR_NOMEM`. Other calls that fail for
  want of room there return that too, and no longer `SH_ERR_STATE`.
- `shrq_killtest` also stops a read of an event while another takes it.

## 0.21.10 (2027-01-01)

Rebuild every program that uses a skiplist, and programs that use a map for the
fixes below. The memory layout has not changed, so existing maps and skiplists
still work. Queues are not affected.

- **Fixed: a pop or an eviction in a skiplist could lose keys when memory ran
  out.** `shr_sl_pop`, and an add or a put that evicts, made a private copy of
  the key that they take out. If `malloc` failed there, the node was freed
  while others still led to it. Its next use for another key then broke the
  order of the skiplist, for every program that uses it: `shr_sl_get` no longer
  found keys that were there, and a walk left most of them out. They now need
  no memory of their own. A skiplist that this has happened to must be created
  again.
- **Fixed: near its size limit, a map or a skiplist could be refused
  memory that it still had.** To grow, it asked for all of the slots that it
  needed and not only for those that were missing, so a large value, or a larger
  index, could be refused, or others evicted for it, although it fitted.
- **Fixed: `shr_map_addv`, `shr_map_putv` and `shr_map_updatev` crashed if their
  only field had a length and a NULL `base`.** They now return `SH_ERR_ARG`.
- **Changed: for several fields, one that has no type, no length or a NULL
  `base` is now `SH_ERR_ARG` too**, as described and as in a queue. It was
  `SH_ERR_NOMEM`, which also means that the map is full. A single field may
  still be empty.
- Fixed: a key of 2^31 bytes or more made the map functions read outside the
  key. It is now `SH_ERR_ARG`.
- Fixed: creating a map called `srand`, so that the program's own `rand()`
  began again, and maps created in the same second had the same hash seed. The
  seed now comes from the system.
- Fixed: the fields that `shr_map_get_attr` describes had whatever was in the
  buffer as their `base`. It is now NULL.

## 0.21.9 (2026-12-31)

Rebuild every program that uses a map with a size limit that evicts. The memory
layout has not changed, so existing maps still work, but one that a program
built with an older version has damaged must be created again. A program that is
not rebuilt can still damage a map for the others. Queues, skiplists, and maps
that have no limit or that refuse when full are not affected.

- **Fixed: an add or a put to a full map that evicts could crash the program, or
  damage the map for every program that uses it.** If the bucket of the new key
  is full and the index cannot grow, the oldest pair in it is evicted. That
  pair's memory was freed without a check that this program had mapped so much of
  the map: if others had made it larger meanwhile, the program read and wrote
  beyond what it had mapped. That ended it with a segmentation fault, or changed
  whatever was there, which could be the header of the same map. It takes a map
  close to its limit, and a program that has not touched the newest part of it.

## 0.21.8 (2026-12-30)

The memory layout has not changed, and nothing needs to be rebuilt at once.

- **Fixed: a call that failed could keep memory and a file descriptor**
  ([#15](https://github.com/bkarr/libshr/issues/15)). An open of a queue, map or
  skiplist kept the name and an extent if the object was there but could not be
  opened (no permission, or too many open files), and the name and the
  descriptor if it could not be mapped. A create kept the descriptor if the
  object could not be given its size, and a destroy kept the name if another
  handle had already destroyed the object. A program that tries again and again
  would in the end run out of descriptors.
- Fixed: a handle whose descriptor was 0, because the program had closed its
  standard input, did not close it.
- `make -C src checkasan` runs the unit tests under the address, leak and
  undefined behaviour sanitizers; so does CI.

## 0.21.7 (2026-12-30)

Rebuild every program that uses a map, and every program on ARM that uses a
queue with adaptive LIFO. The memory layout has not changed, so existing maps
and queues still work. All programs that share a map should be rebuilt: one
that is not can still cause the first fault below for the others, and takes a
slot that a rebuilt one has emptied for one in use, so that the index grows
sooner than it must.

- **Fixed: a key removed from a map while its index grew could be removed
  twice.** A thread that helped to move a bucket, and was held up at one moment
  while others moved the same entry and it was removed, wrote the entry back.
  It was not found by a get, but another remove or a replace of that key that
  was under way at the same time could succeed as well. After a remove, two
  callers had the value and its memory was freed twice, so that later two values
  could share one block; after a replace, the new value was lost. It needs three
  threads or processes and an exact moment; no program is known to have met it.
- **Fixed: `shr_q_remove` could go round for ever on ARM**, at full speed, in
  adaptive LIFO mode: when another thread took the last item off the stack just
  after it had looked, until something was put on the stack again. GCC at `-O3`
  took the head of the stack to be the same each time, which the code let it. On
  x86_64 GCC 13 does not do so.
- `shrq_harness -l` empties a queue in adaptive LIFO mode with all threads at
  once, round after round, which finds the second fault.

## 0.21.6 (2026-12-29)

Rebuild programs that use the three functions below. The memory layout has not
changed, so existing queues still work. Maps and skiplists are not affected.

- **Fixed: `shr_q_exceeds_idle_time` could say yes up to a second too early.**
  With a limit of 1.5 seconds it could return true after 1.0. It compared the
  seconds of the two times before their nanoseconds; and an add at that moment
  could also make it use the seconds of one add with the nanoseconds of another.
- **Fixed: `shr_q_head` could say a queue was empty when it never was**, in
  adaptive LIFO mode: if an item was added to the queue just after it had looked
  there, and the last one then left the stack before it looked there.
- **Fixed: `shr_q_subscribe( q, SQ_EVNT_ALL )` did nothing if any one event was
  subscribed already.** It returned `SH_OK` all the same. Now it subscribes the
  rest too. A program that monitors a queue can get events it did not get before.
- `shrq_killtest` no longer fails now and then on a busy machine, where it
  could report an item that a remove did not find although nothing was wrong.

## 0.21.5 (2026-12-29)

Rebuild every program that uses the queue. The memory layout has not changed, so
existing queues still work. Maps and skiplists are not affected.

- **Fixed: after one `shr_q_prod`, nothing waited on that queue any more.**
  `shr_q_prod` ends the removes that are waiting. But every later
  `shr_q_remove_wait` and `shr_q_remove_timedwait` on that queue, in any process,
  then also returned `SH_ERR_EMPTY` at once instead of waiting. Now it only ends
  the calls that are waiting when it is called. A queue this has happened to
  works again as soon as the programs that wait on it are rebuilt. `sharedq
  pull` without a file calls `shr_q_prod` if a remove is waiting.
- **Fixed: a remove could say a queue was empty while it held an item.** An add
  that was held up or killed just after it linked its item, and another process
  that finished its work for it at the wrong moment, a window of about 15
  instructions, made a remove return `SH_ERR_EMPTY`. The item was not lost, and
  the next remove got it. `shr_q_event`, `shr_q_head` and `shr_q_clean` had the
  same fault.

## 0.21.4 (2026-12-28)

- **Fixed: two ways a queue could stop working, after which adds or removes
  never return.** Both need very unlucky timing, and neither has been seen
  outside a test. Rebuild every program that uses the queue. The memory layout
  has not changed, so existing queues still work, but the first fix below only
  takes effect when a queue is created again. Maps and skiplists are not
  affected.
  - On any processor: a process held up inside its call while the queue's very
    first freed node was being given back could later link its node into the
    middle of the items. Queues created by this version do not have the fault.
  - On ARM64 before ARMv8.4 (Graviton2, for example): a process that finished
    another's half done step, when freeing a node or raising an event, could
    record the end of that list with an out of date number.

## 0.21.3 (2026-12-25)

- **Correction to 0.21.2: more ARM64 programs were affected than its notes
  say.** On Ubuntu 22.04 and Debian 12 the shared `libatomic.so` also takes a
  lock private to the process, so there dynamically linked programs that use
  0.21.1 or earlier can lose updates or hang too. Move them to 0.21.2 or later.
- libshr no longer links with libatomic, and `libshr.so` no longer depends on
  it. Programs that use libshr can drop `-latomic`, unless they need it
  themselves. The code of the library and the memory layout have not changed.

## 0.21.2 (2026-12-25)

- **Fixed: on ARM64, programs that link libatomic statically could lose updates
  or hang.** The 16 byte compare and swap was left to libatomic, and the static
  one of GCC 11 (Amazon Linux 2023) takes a lock private to the process, so
  processes sharing a queue, map or skiplist did not exclude each other. It is
  now done without libatomic, as on x86_64. Rebuild such programs with this
  version. Programs that use the shared `libatomic.so` of Amazon Linux 2023
  were not affected. The memory layout has not changed.

## 0.21.1 (2026-12-23)

Programs that use 0.21.0 should move to this version. The memory layout has not
changed, so existing queues, maps and skiplists still work.

- **Fixed: a map could say it was empty while it held keys.** A process killed
  in the middle of an add leaves `shr_map_count` one too low. When that made it
  0, get, get_attr, get_select, scan, remove and delete reported
  `SH_ERR_EMPTY` without looking. They now always look. The count itself can
  still be wrong by one after such a kill.
- Fixed: adding a queue item larger than 8 GB ended the program with a failed
  assertion, because its block size was computed in 32 bits.
- **Fixed: a lost arrival signal, new in 0.21.0.** When two processes added to
  an empty queue at the same moment, neither might send the `shr_q_listen`
  signal or the `SQ_EVNT_NONEMPTY` event. One of them now always does; as
  before, a listener can also be told of a queue that is empty again when it
  looks. Blocking removes were not affected.
- **Fixed: an object could be opened before it was complete.** A map opened
  while it was being created could miss keys without an error, a skiplist could
  hang, and a creator killed on the way left an object that crashed its users.
  A queue, map or skiplist now gets its name only when it is complete: until
  then, opening it returns `SH_ERR_EXIST`. A creator that is killed leaves the
  name free, and a small file `/dev/shm/.shr_new_*` that can be deleted.
- Fixed: a subscribed event was dropped if another process changed any of the
  queue's flags at the same moment.
- Fixed: `shr_q_addv` with an invalid part leaked the item's shared memory.
- **Only the owner can now read an object's file (mode 0600, was 0644).** Other
  users could read the data in `/dev/shm`, though they could not open the
  object, which needs write access. To share an object between users, change
  the mode or group of its file, as before. Objects that exist keep their mode.

## 0.21.0 (2026-12-23)

**Queues must be created again, and every program that uses a queue rebuilt**:
the memory layout of queues has changed (version 4), and queues made by an
earlier version are refused. Maps and skiplists are not affected.

- **Fixed: a process killed in the middle of a queue call** could leave an item
  that no remove could reach, a wrong `shr_q_count`, or room that no add could
  use, and enough of them blocked the queue for good. Events could be stranded
  in the same way. The queue now keeps working, with its count, order and room
  intact. An item the killed process had already taken is lost with it, and a
  call waiting on the queue may take up to a second to notice what it left.
- The queue is about 7% slower than 0.20.1 in its stress harness.
- `shrq_harness/shrq_killtest` is new: it kills processes in the middle of
  queue calls and checks what they leave.

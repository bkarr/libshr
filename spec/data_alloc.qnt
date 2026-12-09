// -*- mode: Bluespec; -*-
//
// Quint model of the libshr data slot allocator (src/shared_int.c):
//
//   alloc_data_slots   realloc_data_slots, then alloc_new_data
//   find_first_fit     scan up to 3 buckets, starting at the requested size
//   lookup_freed_data  pop a block from a bucket: DWCAS on (head, counter)
//   alloc_new_data     CAS on DATA_ALLOC
//   free_data_slots    push a block onto its bucket: DWCAS on (head, counter)
//
// Each bucket is a counted Treiber stack threaded through the first word of
// the free blocks.  That first word is the block's size while it is
// allocated and the "next" pointer while it is free.
//
// Granularity: every read or write of shared memory is one atomic step.
//
// The queue between the allocating producer and the freeing consumer is
// abstracted to a set (`pool`): an allocated block is handed off in one step
// and any freer may pick up any block in the set.  This allows every order
// of frees that the real queue (FIFO or LIFO) could produce, and more.
//
// Abstractions:
//
//   - a block is an index 1..BLOCKS; only its first two words are modelled
//     (word 0: size / next pointer, word 1: TM_SEC / counter snapshot)
//   - a size is modelled as its bucket index, stored as -(index + 1) so it
//     can never be mistaken for a block index.  In C a size read as a
//     pointer is a small slot index inside the queue header.
//   - extent growth is not modelled; steps are sequentially consistent
//
module data_alloc {

  const NA: int       // allocating processes (producers)
  const NF: int       // freeing processes (consumers)
  const OPS: int      // allocations made by each allocating process
  const BLOCKS: int   // blocks available from alloc_new_data
  const NCLS: int     // number of size classes (buckets) in use

  type DW = { lo: int, hi: int }

  type Proc = {
    pc: str,
    cls: int,    // requested size class
    i: int,      // find_first_fit: bucket being examined
    bkt: int,    // bucket being popped from / pushed to
    lo: int,     // before.low
    hi: int,     // before.high
    nxt: int,    // after.low, or the DATA_ALLOC value read
    blk: int,    // block this process exclusively owns (0 = none)
    done: int,   // completed allocation calls
  }

  type State = {
    w0: int -> int,        // first word of each block: size or next pointer
    w1: int -> int,        // second word of each block
    buckets: int -> DW,    // array[ MEM_BKT_START + 2 * index ], and + 1
    alloc: int,            // DATA_ALLOC, in units of blocks
    procs: int -> Proc,
    pool: Set[int],        // allocated blocks in transit (the queue)
    // ---- ghost state ----
    gcls: int -> int,      // size class each block was carved with, -1 = not yet
    nomem: int,            // allocation calls that returned SH_ERR_NOMEM
    fault: str,
  }

  pure val ALLOCATORS = 0.to(NA - 1)
  pure val PIDS = 0.to(NA + NF - 1)
  pure val CLASSES = 0.to(NCLS - 1)
  pure val ALL_BLOCKS = 1.to(BLOCKS)

  pure val IDLE: Proc =
    { pc: "", cls: 0, i: 0, bkt: 0, lo: 0, hi: 0, nxt: 0, blk: 0, done: 0 }

  pure def sizeOf(c: int): int = -(c + 1)
  pure def isSize(v: int): bool = v < 0
  pure def classOf(v: int): int = -v - 1
  pure def bad(b: int): bool = or { b < 1, b > BLOCKS }

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond and s.fault == "") { ...s, fault: msg } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    and { pc != "done", pc == "T" implies s.pool != Set() }
  }

  // the allocation call has returned
  pure def allocReturn(me: Proc): Proc =
    { ...IDLE, done: me.done + 1, pc: if (me.done + 1 == OPS) "done" else "S" }

  // one atomic step of process p.  c is the size class requested if p is
  // about to start an allocation; b is the block picked up if p is a freer
  // about to take one from the pool.
  pure def advance(s: State, p: int, c: int, b: int): State = {
    val me = s.procs.get(p)
    val pc = me.pc
    val bk = s.buckets.get(me.bkt)

    // ================= alloc_data_slots =================
    if (pc == "S")
      // slots rounded up to a power of two
      s.upd(p, { ...me, pc: "G0", cls: c, i: c })

    // ---- find_first_fit ----
    else if (pc == "G0")
      // for ( retries = 3; retries && index < MEM_SLOTS; retries--, index++ )
      //     if ( array[ bucket ] != 0 ) return bucket;
      if (me.i >= NCLS or me.i >= me.cls + 3) s.upd(p, { ...me, pc: "B1" })
      else if (s.buckets.get(me.i).lo != 0) s.upd(p, { ...me, pc: "P1", bkt: me.i })
      else s.upd(p, { ...me, i: me.i + 1 })

    // ---- lookup_freed_data ----
    else if (pc == "P1")
      // before.low = array[ bucket ]
      s.upd(p, { ...me, pc: "P2", lo: bk.lo })
    else if (pc == "P2")
      // before.high = array[ bucket + 1 ]; if ( before.low == 0 ) return 0
      s.upd(p, { ...me, hi: bk.hi, pc: if (me.lo == 0) "B1" else "P3" })
    else if (pc == "P3")
      // after.low = array[ before.low ]
      s.flt(bad(me.lo), "lookup_freed_data: bucket head is not a block")
        .upd(p, { ...me, pc: "P4", nxt: if (bad(me.lo)) 0 else s.w0.get(me.lo) })
    else if (pc == "P4")
      // DWCAS( &array[ bucket ], &before, after )
      if (bk == { lo: me.lo, hi: me.hi })
        { ...s, buckets: s.buckets.set(me.bkt, { lo: me.nxt, hi: me.hi + 1 }) }
          .upd(p, { ...me, pc: "P5", blk: me.lo })
      else
        s.upd(p, { ...me, pc: "P1" })
    else if (pc == "P5")
      // array[ before.low ] = 1 << ( bucket index + 2 )
      { ...s, w0: s.w0.set(me.blk, sizeOf(me.bkt)) }.upd(p, { ...me, pc: "P6" })
    else if (pc == "P6")
      // realloc_data_slots: memset( &array[ alloc_end + 1 ], 0, slots - 1 )
      { ...s, w1: s.w1.set(me.blk, 0) }.upd(p, { ...me, pc: "H" })

    // ---- alloc_new_data ----
    else if (pc == "B1")
      // node_alloc = array[ DATA_ALLOC ]
      s.upd(p, { ...me, pc: "B2", nxt: s.alloc })
    else if (pc == "B2")
      if (me.nxt > BLOCKS)
        // SH_ERR_NOMEM
        { ...s, nomem: s.nomem + 1 }.upd(p, allocReturn(me))
      else if (s.alloc == me.nxt)
        // CAS( &array[ DATA_ALLOC ], &node_alloc, alloc_end ) succeeded;
        // array[ node_alloc ] = slots
        { ...s, alloc: me.nxt + 1,
          w0: s.w0.set(me.nxt, sizeOf(me.cls)),
          gcls: s.gcls.set(me.nxt, me.cls) }
          .upd(p, { ...me, pc: "H", blk: me.nxt })
      else
        s.upd(p, { ...me, pc: "B1" })

    // ---- block filled in and published on the queue ----
    else if (pc == "H")
      { ...s, pool: s.pool.union(Set(me.blk)) }
        .flt(not(isSize(s.w0.get(me.blk))) or classOf(s.w0.get(me.blk)) < me.cls,
             "alloc_data_slots: returned block is smaller than requested")
        .upd(p, allocReturn(me))

    // ================= free_data_slots =================
    else if (pc == "T")
      // block removed from the queue and copied out
      { ...s, pool: s.pool.exclude(Set(b)) }.upd(p, { ...me, pc: "R0", blk: b })
    else if (pc == "R0")
      // count = array[ slot ]; index = ctz( count ) - 2
      val v = s.w0.get(me.blk)
      s.flt(not(isSize(v)), "free_data_slots: first word of block is not a size")
        .upd(p, { ...me, pc: "R1", bkt: if (isSize(v)) classOf(v) else 0 })
    else if (pc == "R1")
      // array[ slot + 1 ] = array[ bucket + 1 ]
      { ...s, w1: s.w1.set(me.blk, bk.hi) }.upd(p, { ...me, pc: "R2" })
    else if (pc == "R2")
      // array[ slot ] = array[ bucket ]
      { ...s, w0: s.w0.set(me.blk, bk.lo) }.upd(p, { ...me, pc: "R3" })
    else if (pc == "R3")
      // after.high = array[ slot + 1 ] + 1
      // DWCAS( &array[ bucket ], (DWORD*) &array[ slot ], after )
      // -- the expected value is the block's own first two words, and on
      //    failure the current bucket value is written back into them
      if (bk == { lo: s.w0.get(me.blk), hi: s.w1.get(me.blk) })
        { ...s, buckets: s.buckets.set(me.bkt, { lo: me.blk, hi: bk.hi + 1 }) }
          .upd(p, { ...IDLE, pc: "T" })
      else
        { ...s, w0: s.w0.set(me.blk, bk.lo), w1: s.w1.set(me.blk, bk.hi) }
          .upd(p, { ...me, pc: "R1" })

    else s
  }

  // ====================== state machine ======================

  var s: State

  action init = {
    s' = {
      w0: ALL_BLOCKS.mapBy(i => 0),
      w1: ALL_BLOCKS.mapBy(i => 0),
      buckets: CLASSES.mapBy(k => { lo: 0, hi: 0 }),
      alloc: 1,
      procs: PIDS.mapBy(p =>
        { ...IDLE, pc: if (p < NA) (if (OPS > 0) "S" else "done") else "T" }),
      pool: Set(),
      gcls: ALL_BLOCKS.mapBy(i => -1),
      nomem: 0,
      fault: "",
    }
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet c = oneOf(CLASSES)
      nondet b = oneOf(ALL_BLOCKS)
      all {
        canStep(s, p),
        // c only matters when starting an allocation, b when taking a block;
        // pin them otherwise so each step is generated once
        if (s.procs.get(p).pc == "S") true else c == 0,
        if (s.procs.get(p).pc == "T") s.pool.contains(b) else b == 1,
        s' = advance(s, p, c, b),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  // blocks on bucket k's free stack, following first words until 0
  pure def chain(st: State, k: int): { members: Set[int], fin: bool, ok: bool, cur: int } =
    0.to(BLOCKS).fold(
      { members: Set(), fin: false, ok: true, cur: st.buckets.get(k).lo },
      (a, i) =>
        if (a.fin or not(a.ok)) a
        else if (a.cur == 0) { ...a, fin: true }
        else if (bad(a.cur) or a.members.contains(a.cur)) { ...a, ok: false }
        else { ...a, members: a.members.union(Set(a.cur)), cur: st.w0.get(a.cur) })

  val chains = CLASSES.mapBy(k => chain(s, k))
  val freeBlocks = CLASSES.fold(Set(), (acc, k) => acc.union(chains.get(k).members))
  val held = PIDS.map(p => s.procs.get(p).blk).exclude(Set(0))

  /// No out-of-range dereference; no block handed out smaller than asked.
  val noFault = s.fault == ""

  /// Every bucket is a proper stack: valid block indices, no cycle, ends at 0.
  val stacksWellFormed = CLASSES.forall(k => and { chains.get(k).ok, chains.get(k).fin })

  /// A block is on one free stack, or in transit, or owned by exactly one
  /// process.  A violation is a double allocation or a double free.
  val blocksExclusive = and {
    CLASSES.forall(j => CLASSES.forall(k =>
      j < k implies chains.get(j).members.intersect(chains.get(k).members) == Set())),
    freeBlocks.intersect(s.pool) == Set(),
    freeBlocks.intersect(held) == Set(),
    s.pool.intersect(held) == Set(),
    PIDS.forall(p => PIDS.forall(q =>
      (p < q and s.procs.get(p).blk != 0)
        implies s.procs.get(p).blk != s.procs.get(q).blk)),
  }

  /// No block is ever lost: every block carved from DATA_ALLOC is on a free
  /// stack, in transit, or owned by a process.
  val noLeak = freeBlocks.union(s.pool).union(held) == 1.to(s.alloc - 1)

  /// A block keeps the size it was carved with: it sits on the bucket for
  /// that size, and carries that size in its first word while allocated.
  val sizePreserved = and {
    CLASSES.forall(k => chains.get(k).members.forall(b => s.gcls.get(b) == k)),
    s.pool.forall(b => s.w0.get(b) == sizeOf(s.gcls.get(b))),
  }

  /// Once everything has stopped, every block is back on a free stack.
  val allReturned = quiescent implies and {
    s.pool == Set(), held == Set(), freeBlocks == 1.to(s.alloc - 1),
  }

  val safety = and {
    noFault, stacksWellFormed, blocksExclusive, noLeak, sizePreserved, allReturned,
  }
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// one size class, enough operations for a block to be popped, reused and
// pushed back under a stalled pop (large: use a long TLC run)
module alloc_1cls {
  import data_alloc(NA = 2, NF = 2, OPS = 3, BLOCKS = 4, NCLS = 1).*
}

// the smallest instance in which a stalled pop can see its block popped,
// its successor popped, and the block pushed back (the classic stack ABA)
module alloc_aba {
  import data_alloc(NA = 2, NF = 1, OPS = 3, BLOCKS = 2, NCLS = 1).*
}

// two size classes: a small request may be served from the larger bucket
module alloc_2cls {
  import data_alloc(NA = 2, NF = 2, OPS = 2, BLOCKS = 4, NCLS = 2).*
}

// smallest concurrent instance
module alloc_small {
  import data_alloc(NA = 2, NF = 2, OPS = 2, BLOCKS = 4, NCLS = 1).*
}

// three allocators against one freer
module alloc_3a1f {
  import data_alloc(NA = 3, NF = 1, OPS = 1, BLOCKS = 3, NCLS = 1).*
}

// one allocator cycling blocks through two freers
module alloc_1a2f {
  import data_alloc(NA = 1, NF = 2, OPS = 4, BLOCKS = 4, NCLS = 1).*
}

// too few blocks: allocations fail with SH_ERR_NOMEM
module alloc_nomem {
  import data_alloc(NA = 2, NF = 1, OPS = 3, BLOCKS = 1, NCLS = 2).*
}

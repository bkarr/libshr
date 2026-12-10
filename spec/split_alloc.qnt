// -*- mode: Bluespec; -*-
//
// Quint model of the splitting allocation path of libshr (src/shared_int.c),
// which shared_map uses for pairs and index segments:
//
//   alloc_exact_data   pop a block from the free list of the wanted size
//                      class or any larger one, else alloc_new_data
//   pop_freed_class    pop from one free list: DWCAS on (head, counter)
//   reuse_data_slots   halve the block until it is the wanted size, pushing
//                      each upper half onto the free list of its own size
//   free_data_slots    push a block: DWCAS on (head, counter)
//   alloc_new_data     CAS on DATA_ALLOC
//
// data_alloc.qnt models the older path (alloc_data_slots), in which a block
// never changes size.  Here it does, so memory is modelled in units of the
// smallest block: a block of class k starts at some unit and covers 2^k of
// them.  The first word of a block holds its size while it is allocated and
// the free list link while it is free; the second holds a counter snapshot
// while it is being pushed.
//
// Each process repeats: allocate a block of some class, then free it.
// A ghost set per process records the units it owns exclusively.
//
// Granularity: every read or write of shared memory is one atomic step.
//
// Abstractions:
//
//   - a size is stored as -(class + 1) so it cannot be taken for an address
//   - only the first two words of a block are modelled
//   - extent growth and the size limit are a fixed number of units, MEM
//   - sequentially consistent; the CAS and DWCAS in the C are acquire/release
//
module split_alloc {

  const NP: int               // processes
  const OPS: int              // allocate/free rounds per process
  const NCLS: int             // size classes: 0 .. NCLS-1
  const MEM: int              // units of memory, numbered from 1
  const INIT_FREE: List[int]  // classes of blocks free at the start
  const REQ: Set[int]         // classes a process may ask for
  const COUNTED: bool         // bump the list counter on pop and push
  const RESTORE_SIZE: bool    // write a popped block's size before splitting

  type DW = { lo: int, hi: int }

  type Proc = {
    pc: str,
    want: int,      // class asked for
    idx: int,       // free list being popped
    lo: int,        // before.low
    hi: int,        // before.high
    nxt: int,       // after.low, or DATA_ALLOC as read
    slot: int,      // block being allocated
    cur: int,       // its class while it is being split
    blk: int,       // block being pushed
    bcls: int,      // its class
    ret: str,       // where to go after the push
    held: int,      // block held between allocate and free, 0 = none
    hcls: int,
    done: int,
    own: Set[int],  // ghost: units owned
  }

  type State = {
    w0: int -> int,
    w1: int -> int,
    buckets: int -> DW,
    alloc: int,             // DATA_ALLOC: first unit never allocated
    procs: int -> Proc,
    splits: int,            // ghost
    faults: Set[str],
  }

  pure val PIDS = 0.to(NP - 1)
  pure val CLASSES = 0.to(NCLS - 1)
  pure val UNITS = 1.to(MEM)

  pure def sizeOf(c: int): int = -(c + 1)
  pure def isSize(v: int): bool = v < 0
  pure def classOf(v: int): int = -v - 1
  pure def span(b: int, c: int): Set[int] = b.to(b + 2^c - 1)
  pure def bad(b: int): bool = or { b < 1, b > MEM }

  pure val IDLE: Proc = {
    pc: "idle", want: 0, idx: 0, lo: 0, hi: 0, nxt: 0, slot: 0, cur: 0,
    blk: 0, bcls: 0, ret: "", held: 0, hcls: 0, done: 0, own: Set(),
  }

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def canStep(s: State, p: int): bool = s.procs.get(p).pc != "end"

  pure def push(me: Proc, b: int, ret: str): Proc =
    { ...me, pc: "P0", blk: b, ret: ret }

  pure def advance(s: State, p: int, c: int): State = {
    val me = s.procs.get(p)
    val pc = me.pc

    if (pc == "idle")
      if (me.done >= OPS) s.upd(p, { ...me, pc: "end" })
      else s.upd(p, { ...me, pc: "A1", want: c, idx: c })

    // ---- pop_freed_class( idx ) ---------------------------------------
    else if (pc == "A1")
      s.upd(p, { ...me, pc: "A2", lo: s.buckets.get(me.idx).lo })
    else if (pc == "A2") {
      val hi = s.buckets.get(me.idx).hi
      if (me.lo == 0)
        // this list is empty: try the next larger class
        if (me.idx + 1 < NCLS) s.upd(p, { ...me, pc: "A1", idx: me.idx + 1 })
        else s.upd(p, { ...me, pc: "N1" })
      else
        s.upd(p, { ...me, pc: "A3", hi: hi })
    }
    else if (pc == "A3")
      if (bad(me.lo))
        s.flt(true, "list head is not a block").upd(p, { ...me, pc: "end" })
      else
        s.upd(p, { ...me, pc: "A4", nxt: s.w0.get(me.lo) })
    else if (pc == "A4") {
      val b = s.buckets.get(me.idx)
      if (b.lo == me.lo and b.hi == me.hi)
        { ...s, buckets: s.buckets.set(me.idx,
                  { lo: me.nxt, hi: if (COUNTED) me.hi + 1 else me.hi }) }
          .flt(isSize(me.nxt), "a size was installed as a list head")
          .upd(p, { ...me, pc: if (RESTORE_SIZE) "A5" else "R0",
                    slot: me.lo, own: span(me.lo, me.idx) })
      else
        s.upd(p, { ...me, pc: "A1" })
    }
    else if (pc == "A5")
      // the free list link overwrote the block's size
      { ...s, w0: s.w0.set(me.slot, sizeOf(me.idx)) }.upd(p, { ...me, pc: "R0" })

    // ---- reuse_data_slots( slot, want ) -------------------------------
    else if (pc == "R0") {
      val v = s.w0.get(me.slot)
      if (not(isSize(v)) or classOf(v) < me.want or classOf(v) >= NCLS)
        s.flt(true, "block to reuse has no valid size").upd(p, { ...me, pc: "end" })
      else
        s.upd(p, { ...me, pc: "R1", cur: classOf(v) })
    }
    else if (pc == "R1")
      if (me.cur > me.want) {
        // give back the upper half
        val half = me.cur - 1
        val piece = me.slot + 2^half
        { ...s, w0: s.w0.set(piece, sizeOf(half)), splits: s.splits + 1 }
          .upd(p, push({ ...me, cur: half }, piece, "R1"))
      } else
        { ...s, w0: s.w0.set(me.slot, sizeOf(me.want)) }
          .upd(p, { ...me, pc: "H", held: me.slot, hcls: me.want })

    // ---- alloc_new_data ------------------------------------------------
    else if (pc == "N1")
      s.upd(p, { ...me, pc: "N2", nxt: s.alloc })
    else if (pc == "N2")
      if (me.nxt + 2^me.want - 1 > MEM)
        s.upd(p, { ...IDLE, done: me.done + 1 })       // no memory
      else if (s.alloc == me.nxt)
        { ...s, alloc: me.nxt + 2^me.want }
          .upd(p, { ...me, pc: "N3", slot: me.nxt, own: span(me.nxt, me.want) })
      else
        s.upd(p, { ...me, pc: "N1" })
    else if (pc == "N3")
      { ...s, w0: s.w0.set(me.slot, sizeOf(me.want)) }
        .upd(p, { ...me, pc: "H", held: me.slot, hcls: me.want })

    // ---- the caller uses the block, then frees it ----------------------
    else if (pc == "H")
      s.upd(p, push({ ...me, held: 0 }, me.held, "F9"))
    else if (pc == "F9")
      s.upd(p, { ...IDLE, done: me.done + 1 })

    // ---- free_data_slots( blk ) ----------------------------------------
    else if (pc == "P0") {
      val v = s.w0.get(me.blk)
      if (not(isSize(v)) or classOf(v) >= NCLS)
        s.flt(true, "freed block has no valid size").upd(p, { ...me, pc: "end" })
      else
        s.upd(p, { ...me, pc: "P1", bcls: classOf(v) })
    }
    else if (pc == "P1")
      { ...s, w1: s.w1.set(me.blk, s.buckets.get(me.bcls).hi) }.upd(p, { ...me, pc: "P2" })
    else if (pc == "P2")
      { ...s, w0: s.w0.set(me.blk, s.buckets.get(me.bcls).lo) }.upd(p, { ...me, pc: "P3" })
    else if (pc == "P3") {
      val b = s.buckets.get(me.bcls)
      val hi = s.w1.get(me.blk)
      if (b.lo == s.w0.get(me.blk) and b.hi == hi)
        { ...s, buckets: s.buckets.set(me.bcls,
                  { lo: me.blk, hi: if (COUNTED) hi + 1 else hi }) }
          .upd(p, { ...me, pc: me.ret, own: me.own.exclude(span(me.blk, me.bcls)) })
      else
        s.upd(p, { ...me, pc: "P1" })
    }
    else s
  }

  var s: State

  // blocks free at the start are laid out from unit 1, in list order
  pure val N0 = length(INIT_FREE)
  pure def startOf(i: int): int =
    1 + 0.to(i - 1).fold(0, (a, j) => a + 2^(INIT_FREE[j]))
  // the next later block of the same class, or 0
  pure def linkOf(i: int): int = {
    val later = (i + 1).to(N0 - 1).filter(j => INIT_FREE[j] == INIT_FREE[i])
    if (later == Set()) 0 else startOf(later.fold(N0, (a, j) => if (j < a) j else a))
  }

  action init = {
    s' = {
      w0: UNITS.mapBy(u => {
        val at = 0.to(N0 - 1).filter(i => startOf(i) == u)
        if (at == Set()) 0 else linkOf(at.fold(0, (a, i) => i)) }),
      w1: UNITS.mapBy(u => 0),
      buckets: CLASSES.mapBy(k => {
        val same = 0.to(N0 - 1).filter(i => INIT_FREE[i] == k)
        { lo: if (same == Set()) 0 else startOf(same.fold(N0, (a, i) => if (i < a) i else a)),
          hi: 0 } }),
      alloc: startOf(N0),
      procs: PIDS.mapBy(p => IDLE),
      splits: 0,
      faults: Set(),
    }
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet c = oneOf(REQ)
      all {
        canStep(s, p),
        s' = advance(s, p, c),
      }
    },
    all { quiescent, s' = s },
  }

  // ---- properties -----------------------------------------------------

  // walk the free list of class k
  pure def chain(st: State, k: int): { members: Set[int], fin: bool, ok: bool, cur: int } =
    0.to(MEM).fold(
      { members: Set(), fin: false, ok: true, cur: st.buckets.get(k).lo },
      (a, i) =>
        if (a.fin or not(a.ok)) a
        else if (a.cur == 0) { ...a, fin: true }
        else if (bad(a.cur) or a.members.contains(a.cur)) { ...a, ok: false }
        else { ...a, members: a.members.union(Set(a.cur)), cur: st.w0.get(a.cur) })

  val chains = CLASSES.mapBy(k => chain(s, k))
  val freeSpans: Set[Set[int]] =
    CLASSES.map(k => chains.get(k).members.map(b => span(b, k))).flatten()
  val freeUnits = freeSpans.flatten()
  val ownUnits = PIDS.map(p => s.procs.get(p).own).flatten()
  pure def total(xs: Set[Set[int]]): int = xs.fold(0, (a, x) => a + x.size())

  val noFault = s.faults == Set()

  // every free list ends, holds only block addresses, and has no cycle
  val stacksWellFormed = CLASSES.forall(k => and { chains.get(k).ok, chains.get(k).fin })

  // no unit is in two free blocks, owned by two processes, or both free
  // and owned
  val exclusive = and {
    total(freeSpans) == freeUnits.size(),
    total(PIDS.map(p => s.procs.get(p).own)) == ownUnits.size(),
    freeUnits.intersect(ownUnits) == Set(),
  }

  // every unit ever allocated is free or owned, at all times; and nothing
  // beyond DATA_ALLOC is
  val noLeak = freeUnits.union(ownUnits) == 1.to(s.alloc - 1)

  // a block handed to the caller has the size asked for
  val sizeRight = PIDS.forall(p => {
    val m = s.procs.get(p)
    m.pc == "H" implies and {
      s.w0.get(m.held) == sizeOf(m.hcls),
      m.own == span(m.held, m.hcls) } })

  // at the end everything is back on the free lists
  val allReturned = quiescent implies freeUnits == 1.to(s.alloc - 1)

  // Witnesses, expected to be VIOLATED
  val neverSplit = s.splits == 0
  val neverQuiet = not(quiescent)

  val safety = and { noFault, stacksWellFormed, exclusive, noLeak, sizeRight, allReturned }
}

// ---------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------

// one block of 4 units, no unused memory: two processes split it
module salloc_split {
  import split_alloc(NP = 2, OPS = 2, NCLS = 3, MEM = 4, INIT_FREE = [2],
                     REQ = Set(0), COUNTED = true, RESTORE_SIZE = true).*
}

// requests of two sizes, so a piece freed by one is split again by another
module salloc_mixed {
  import split_alloc(NP = 2, OPS = 2, NCLS = 3, MEM = 6, INIT_FREE = [2],
                     REQ = Set(0, 1), COUNTED = true, RESTORE_SIZE = true).*
}

// three processes
module salloc_3 {
  import split_alloc(NP = 3, OPS = 1, NCLS = 3, MEM = 4, INIT_FREE = [2],
                     REQ = Set(0, 1), COUNTED = true, RESTORE_SIZE = true).*
}

// two blocks of the same class on one list, three processes: pops race
module salloc_pop {
  import split_alloc(NP = 3, OPS = 2, NCLS = 2, MEM = 4, INIT_FREE = [1, 1],
                     REQ = Set(0, 1), COUNTED = true, RESTORE_SIZE = true).*
}

// the same with one round each, small enough to check exhaustively
module salloc_pop1 {
  import split_alloc(NP = 3, OPS = 1, NCLS = 2, MEM = 4, INIT_FREE = [1, 1],
                     REQ = Set(0, 1), COUNTED = true, RESTORE_SIZE = true).*
}

// nothing free and too little unused memory for everyone
module salloc_nomem {
  import split_alloc(NP = 2, OPS = 2, NCLS = 2, MEM = 3, INIT_FREE = [],
                     REQ = Set(0, 1), COUNTED = true, RESTORE_SIZE = true).*
}

// ---- rule removed: expected to FAIL -----------------------------------

// no counter: a pop can succeed against a list that changed and changed back
module salloc_aba {
  import split_alloc(NP = 3, OPS = 2, NCLS = 2, MEM = 4, INIT_FREE = [1, 1],
                     REQ = Set(0, 1), COUNTED = false, RESTORE_SIZE = true).*
}

// the popped block's size is not rewritten before it is split
module salloc_no_size {
  import split_alloc(NP = 2, OPS = 1, NCLS = 3, MEM = 8, INIT_FREE = [2, 2],
                     REQ = Set(0), COUNTED = true, RESTORE_SIZE = false).*
}

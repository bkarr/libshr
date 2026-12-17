// -*- mode: Bluespec; -*-
//
// split_alloc.qnt under ARM weak memory: the splitting allocation path of
// src/shared_int.c, which shared_map uses for pairs and index segments.
//
//   alloc_exact_data   pop a block from the free list of the wanted size
//                      class or any larger one, else alloc_new_data
//   pop_freed_class    pop from one free list: load the head's low and
//                      high words, then the top's next, then DWCAS
//   reuse_data_slots   halve the block until it is the wanted size, pushing
//                      each upper half onto the free list of its own size
//   free_data_slots    push a block: copy the head into the block's first
//                      two words with plain loads and stores, then DWCAS the
//                      head from them
//   alloc_new_data     load DATA_ALLOC, then CAS it
//
// The blocks, sizes, ghost ownership and properties are those of
// split_alloc.qnt; read it first.  The difference is memory.
//
// Memory model: the view-based model of weak_mem.qnt, shared_map_wm.qnt and
// shared_skiplist_wm.qnt (Promising-ARM style, without promises).  Memory
// keeps every write to a word with a global timestamp.  A process has
//
//     vrNew     lower bound on every later load
//     coh[x]    the newest write to x it has seen or made
//
//   - a plain load of x with bound B = max( view of the address, vrNew,
//     coh[x] ) returns the last write to x at or before B, or any later one.
//     It does not raise vrNew.
//   - an ordered load (ALOAD, LDAR) does the same, then raises vrNew to what
//     it read, so every later load is at least as new
//   - ORDER_READS() raises vrNew to the views of the loads before it
//   - a load whose address came from an earlier load is not older than that
//     load (address dependency): the pop's read of the top's next is at
//     least as new as its read of the top
//   - CAS and DWCAS read the latest write and are acquire + release, as the
//     macros in src/shared_int.h are
//
// POP names the ordering of pop_freed_class's three loads:
//
//     "acquire"  each an ordered load
//     "fence"    plain, with ORDER_READS() after both words of the head,
//                before the next: the C as it stands
//     "plain"    plain, no fence: the C before the fix, which
//                shared_skiplist_wm_pool.qnt found unsound
//
// Every other load is plain, as in the C: the push's loads of the head,
// reuse_data_slots's and free_data_slots's loads of a block's size (the
// process's own write), and alloc_new_data's load of DATA_ALLOC.  A failed
// DWCAS in the push writes the head it found into the block's first two
// words (__atomic_compare_exchange's expected argument is the block itself),
// as the C does, before the loop copies the head again.
//
// The caller's use of a block is not modelled beyond its size word: without
// promises every store takes effect in program order, so a store of the
// caller's own data would check only what `exclusive` already checks.
//
// State reduction: a write that no process can still read is dropped, and
// timestamps are renumbered by rank after every step (canon).  Both keep
// every comparison between a view and a timestamp, so they change no
// behaviour; without them the histories make every interleaving a new state.
//
// Abstractions, beyond those of split_alloc.qnt:
//
//   - no promises (stores take effect in program order), no load buffering,
//     no compiler reordering; extent growth (insure_in_range) is not modelled
//   - a load may choose among at most KMAX + 1 writes (a fault if more)
//
module split_alloc_wm {

  const NP: int               // processes
  const OPS: int              // allocate/free rounds per process
  const NCLS: int             // size classes: 0 .. NCLS-1
  const MEM: int              // units of memory, numbered from 1
  const INIT_FREE: List[int]  // classes of blocks free at the start
  const REQ: Set[int]         // classes a process may ask for
  const COUNTED: bool         // bump the list counter on pop and push
  const RESTORE_SIZE: bool    // write a popped block's size before splitting
  const POP: str              // "acquire", "fence" or "plain"
  const KMAX: int             // model bound: most writes one load may choose between, less 1

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    want: int,      // class asked for
    idx: int,       // free list being popped
    lo: int,        // before.low
    lov: int,       // the view it was read at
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
    vrNew: int,
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    procs: int -> Proc,
    splits: int,            // ghost
    stale: int,             // ghost: 1 once a load has returned an older write than the latest
    faults: Set[str],
  }

  pure val PIDS = 0.to(NP - 1)
  pure val CLASSES = 0.to(NCLS - 1)
  pure val UNITS = 1.to(MEM)

  // locations
  pure def W0(u: int): int = u                  // a block's first word: size or link
  pure def W1(u: int): int = 100 + u            // its second: counter while pushed
  pure def BLO(k: int): int = 300 + 2 * k       // free list k: head
  pure def BHI(k: int): int = 301 + 2 * k       // free list k: counter
  pure val ALLOC = 400                          // DATA_ALLOC
  pure val NOLOC = -1
  pure val LOCS: Set[int] =
    UNITS.map(u => Set(W0(u), W1(u))).flatten()
      .union(CLASSES.map(k => Set(BLO(k), BHI(k))).flatten())
      .union(Set(ALLOC))

  pure def sizeOf(c: int): int = -(c + 1)
  pure def isSize(v: int): bool = v < 0
  pure def classOf(v: int): int = -v - 1
  pure def span(b: int, c: int): Set[int] = b.to(b + 2^c - 1)
  pure def bad(b: int): bool = or { b < 1, b > MEM }
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val IDLE: Proc = {
    pc: "idle", want: 0, idx: 0, lo: 0, lov: 0, hi: 0, nxt: 0, slot: 0, cur: 0,
    blk: 0, bcls: 0, ret: "", held: 0, hcls: 0, done: 0, own: Set(),
    vrNew: 0, coh: LOCS.mapBy(x => 0),
  }

  // a new round keeps the memory views
  pure def fresh(me: Proc, done: int): Proc =
    { ...IDLE, done: done, vrNew: me.vrNew, coh: me.coh }

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def canStep(s: State, p: int): bool = s.procs.get(p).pc != "end"

  pure def push(me: Proc, b: int, ret: str): Proc =
    { ...me, pc: "P0", blk: b, ret: ret }

  // ---- memory ----

  pure def latest(s: State, x: int): Write = {
    val h = s.mem.get(x)
    h[h.length() - 1]
  }
  pure def now(s: State, x: int): int = latest(s, x).v

  pure def wr(s: State, x: int, v: int, ts: int): State =
    { ...s, mem: s.mem.set(x, s.mem.get(x).append({ ts: ts, v: v })) }

  // a plain store
  pure def store(s: State, me: Proc, x: int, v: int): { s: State, me: Proc } =
    { s: { ...wr(s, x, v, s.clock), clock: s.clock + 1 },
      me: { ...me, coh: me.coh.set(x, s.clock) } }

  pure def cands(s: State, me: Proc, x: int, va: int): List[Write] = {
    val h = s.mem.get(x)
    val bound = max2(max2(va, me.vrNew), me.coh.get(x))
    val start = h.indices().filter(i => h[i].ts <= bound)
                 .fold(0, (a, i) => if (i > a) i else a)
    h.slice(start, h.length())
  }

  // the location the next step loads, the view of its address, and whether
  // the load is ordered; NOLOC if the step is not a load
  pure def loadOf(me: Proc): (int, int, bool) = {
    val pc = me.pc
    if (pc == "A1") (BLO(me.idx), 0, POP == "acquire")
    else if (pc == "A2") (BHI(me.idx), 0, POP == "acquire")
    else if (pc == "A3") (if (bad(me.lo)) NOLOC else W0(me.lo), me.lov, POP == "acquire")
    else if (pc == "R0") (W0(me.slot), 0, false)
    else if (pc == "N1") (ALLOC, 0, false)
    else if (pc == "P0") (W0(me.blk), 0, false)
    else if (pc == "P1") (BHI(me.bcls), 0, false)
    else if (pc == "P2") (BLO(me.bcls), 0, false)
    else (NOLOC, 0, false)
  }

  pure def choices(s: State, p: int): int = {
    val me = s.procs.get(p)
    val l = loadOf(me)
    if (l._1 == NOLOC) 1 else cands(s, me, l._1, l._2).length()
  }

  // DWCAS (acquire + release) of the double word at lo, hi
  pure def dwcasAt(s: State, me: Proc, lo: int, hi: int, expLo: int, expHi: int,
                   newLo: int, newHi: int): { ok: bool, s: State, me: Proc } = {
    val a = latest(s, lo)
    val b = latest(s, hi)
    val acq = max2(me.vrNew, max2(a.ts, b.ts))
    val ts = s.clock
    if (a.v == expLo and b.v == expHi)
      { ok: true,
        s: { ...wr(wr(s, lo, newLo, ts), hi, newHi, ts), clock: ts + 1 },
        me: { ...me, vrNew: acq, coh: me.coh.set(lo, ts).set(hi, ts) } }
    else
      { ok: false, s: s, me: { ...me, vrNew: acq, coh: me.coh.set(lo, a.ts).set(hi, b.ts) } }
  }

  pure def advance(s: State, p: int, c: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val ld = loadOf(me0)
    val isLoad = ld._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, ld._1, ld._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    val vw = max2(max2(ld._2, me0.vrNew), w.ts)      // view the value was read at
    val me = if (not(isLoad)) me0
             else if (ld._3) { ...me0, vrNew: vw, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)) }
             else { ...me0, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)) }
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    if (pc == "idle")
      if (me.done >= OPS) s.upd(p, { ...me, pc: "end" })
      else s.upd(p, { ...me, pc: "A1", want: c, idx: c })

    // ---- pop_freed_class( idx ) ---------------------------------------
    else if (pc == "A1")
      s0.upd(p, { ...me, pc: "A2", lo: v, lov: vw })
    else if (pc == "A2")
      if (me.lo == 0)
        // this list is empty: try the next larger class
        if (me.idx + 1 < NCLS) s0.upd(p, { ...me, pc: "A1", idx: me.idx + 1 })
        else s0.upd(p, { ...me, pc: "N1" })
      else
        // POP = "fence": ORDER_READS() after both words of the head
        s0.upd(p, { ...me, pc: "A3", hi: v,
                    vrNew: if (POP == "fence") max2(me.vrNew, max2(me.lov, vw)) else me.vrNew })
    else if (pc == "A3")
      if (bad(me.lo))
        s.flt(true, "list head is not a block").upd(p, { ...me, pc: "end" })
      else
        s0.upd(p, { ...me, pc: "A4", nxt: v })
    else if (pc == "A4") {
      val r = dwcasAt(s, me, BLO(me.idx), BHI(me.idx), me.lo, me.hi,
                      me.nxt, if (COUNTED) me.hi + 1 else me.hi)
      if (r.ok)
        r.s.flt(isSize(me.nxt), "a size was installed as a list head")
           .flt(bad(me.nxt) and me.nxt != 0, "a list head is not a block")
           .upd(p, { ...r.me, pc: if (RESTORE_SIZE) "A5" else "R0",
                     slot: me.lo, own: span(me.lo, me.idx) })
      else
        r.s.upd(p, { ...r.me, pc: "A1" })
    }
    else if (pc == "A5") {
      // the free list link overwrote the block's size
      val t = store(s, me, W0(me.slot), sizeOf(me.idx))
      t.s.upd(p, { ...t.me, pc: "R0" })
    }

    // ---- reuse_data_slots( slot, want ) -------------------------------
    else if (pc == "R0")
      if (not(isSize(v)) or classOf(v) < me.want or classOf(v) >= NCLS)
        s0.flt(true, "block to reuse has no valid size").upd(p, { ...me, pc: "end" })
      else
        s0.upd(p, { ...me, pc: "R1", cur: classOf(v) })
    else if (pc == "R1")
      if (me.cur > me.want) {
        // give back the upper half
        val half = me.cur - 1
        val piece = me.slot + 2^half
        val t = store(s, me, W0(piece), sizeOf(half))
        { ...t.s, splits: t.s.splits + 1 }.upd(p, push({ ...t.me, cur: half }, piece, "R1"))
      } else {
        val t = store(s, me, W0(me.slot), sizeOf(me.want))
        t.s.upd(p, { ...t.me, pc: "H", held: me.slot, hcls: me.want })
      }

    // ---- alloc_new_data ------------------------------------------------
    else if (pc == "N1")
      s0.upd(p, { ...me, pc: "N2", nxt: v })
    else if (pc == "N2") {
      val a = latest(s, ALLOC)
      val me2 = { ...me, vrNew: max2(me.vrNew, a.ts), coh: me.coh.set(ALLOC, a.ts) }
      if (me.nxt + 2^me.want - 1 > MEM)
        s.upd(p, fresh(me, me.done + 1))                // no memory
      else if (a.v == me.nxt) {
        val ts = s.clock
        { ...wr(s, ALLOC, me.nxt + 2^me.want, ts), clock: ts + 1 }
          .upd(p, { ...me2, pc: "N3", slot: me.nxt, own: span(me.nxt, me.want),
                    coh: me2.coh.set(ALLOC, ts) })
      } else
        s.upd(p, { ...me2, pc: "N1" })
    }
    else if (pc == "N3") {
      val t = store(s, me, W0(me.slot), sizeOf(me.want))
      t.s.upd(p, { ...t.me, pc: "H", held: me.slot, hcls: me.want })
    }

    // ---- the caller uses the block, then frees it ----------------------
    else if (pc == "H")
      s.upd(p, push({ ...me, held: 0 }, me.held, "F9"))
    else if (pc == "F9")
      s.upd(p, fresh(me, me.done + 1))

    // ---- free_data_slots( blk ) ----------------------------------------
    else if (pc == "P0")
      if (not(isSize(v)) or classOf(v) >= NCLS)
        s0.flt(true, "freed block has no valid size").upd(p, { ...me, pc: "end" })
      else
        s0.upd(p, { ...me, pc: "P1", bcls: classOf(v) })
    else if (pc == "P1") {
      // array[ slot + 1 ] = array[ bucket + 1 ]
      val t = store(s0, me, W1(me.blk), v)
      t.s.upd(p, { ...t.me, pc: "P2" })
    }
    else if (pc == "P2") {
      // array[ slot ] = array[ bucket ]
      val t = store(s0, me, W0(me.blk), v)
      t.s.upd(p, { ...t.me, pc: "P3" })
    }
    else if (pc == "P3") {
      // the expected value is the block's own first two words
      val elo = now(s, W0(me.blk))
      val ehi = now(s, W1(me.blk))
      val r = dwcasAt(s, me, BLO(me.bcls), BHI(me.bcls), elo, ehi,
                      me.blk, if (COUNTED) ehi + 1 else ehi)
      if (r.ok)
        r.s.upd(p, { ...r.me, pc: me.ret, own: me.own.exclude(span(me.blk, me.bcls)) })
      else {
        // a failed DWCAS writes the head it found into the expected words
        val t1 = store(r.s, r.me, W0(me.blk), now(s, BLO(me.bcls)))
        val t2 = store(t1.s, t1.me, W1(me.blk), now(s, BHI(me.bcls)))
        t2.s.upd(p, { ...t2.me, pc: "P1" })
      }
    }
    else s
  }

  // ---- state reduction ----

  // the lowest bound any process that has steps left may load x at
  pure def floorOf(s: State, x: int): int = {
    val live = PIDS.filter(p => s.procs.get(p).pc != "end")
    if (live == Set()) s.clock
    else live.fold(s.clock, (a, p) => {
      val m = s.procs.get(p)
      val b = max2(m.vrNew, m.coh.get(x))
      if (b < a) b else a })
  }

  // drop the writes to x older than the last one at or before the floor
  pure def prune(s: State, x: int): List[Write] = {
    val h = s.mem.get(x)
    val f = floorOf(s, x)
    val start = h.indices().filter(i => h[i].ts <= f).fold(0, (a, i) => if (i > a) i else a)
    h.slice(start, h.length())
  }

  // renumber: a view or timestamp v becomes the number of kept timestamps at
  // or below it, which keeps every comparison between them
  pure def canon(s: State): State = {
    val mem1 = LOCS.mapBy(x => prune(s, x))
    val tss = LOCS.fold(Set(), (a, x) => a.union(mem1.get(x).foldl(Set(), (b, w) => b.union(Set(w.ts)))))
    def r(v: int): int = tss.filter(t => t <= v).size()
    { ...s,
      mem: LOCS.mapBy(x => mem1.get(x).foldl([], (l, w) => l.append({ ts: r(w.ts), v: w.v }))),
      clock: tss.size() + 1,
      procs: PIDS.mapBy(p => {
        val m = s.procs.get(p)
        { ...m, vrNew: r(m.vrNew), lov: r(m.lov), coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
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
  pure def initVal(x: int): int =
    if (UNITS.contains(x)) {
      val at = 0.to(N0 - 1).filter(i => startOf(i) == x)
      if (at == Set()) 0 else linkOf(at.fold(0, (a, i) => i))
    }
    else if (x == ALLOC) startOf(N0)
    else if (CLASSES.exists(k => x == BLO(k))) {
      val k = (x - 300) / 2
      val same = 0.to(N0 - 1).filter(i => INIT_FREE[i] == k)
      if (same == Set()) 0 else startOf(same.fold(N0, (a, i) => if (i < a) i else a))
    }
    else 0

  action init = {
    s' = {
      mem: LOCS.mapBy(x => [{ ts: 0, v: initVal(x) }]),
      clock: 1,
      procs: PIDS.mapBy(p => IDLE),
      splits: 0,
      stale: 0,
      faults: Set(),
    }
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet c = oneOf(REQ)
      nondet k = oneOf(0.to(KMAX))
      all {
        canStep(s, p),
        k < choices(s, p),
        val nx = advance(s, p, c, k)
        s' = canon(if (k < choices(s, p) - 1) { ...nx, stale: min2(nx.stale + 1, 1) } else nx),
      }
    },
    all { quiescent, s' = s },
  }

  // ---- properties (those of split_alloc.qnt, on the latest writes) ----

  pure def chain(st: State, k: int): { members: Set[int], fin: bool, ok: bool, cur: int } =
    0.to(MEM).fold(
      { members: Set(), fin: false, ok: true, cur: now(st, BLO(k)) },
      (a, i) =>
        if (a.fin or not(a.ok)) a
        else if (a.cur == 0) { ...a, fin: true }
        else if (bad(a.cur) or a.members.contains(a.cur)) { ...a, ok: false }
        else { ...a, members: a.members.union(Set(a.cur)), cur: now(st, W0(a.cur)) })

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
  val noLeak = freeUnits.union(ownUnits) == 1.to(now(s, ALLOC) - 1)

  // a block handed to the caller has the size asked for
  val sizeRight = PIDS.forall(p => {
    val m = s.procs.get(p)
    m.pc == "H" implies and {
      now(s, W0(m.held)) == sizeOf(m.hcls),
      m.own == span(m.held, m.hcls) } })

  // at the end everything is back on the free lists
  val allReturned = quiescent implies freeUnits == 1.to(now(s, ALLOC) - 1)

  // Witnesses, expected to be VIOLATED
  val neverSplit = s.splits == 0
  val neverQuiet = not(quiescent)
  // no load ever returned a write older than the latest
  val neverStale = s.stale == 0

  val safety = and { noFault, stacksWellFormed, exclusive, noLeak, sizeRight, allReturned }
}

// ---------------------------------------------------------------------
// Configurations, expected to PASS `safety`: the C as it stands (POP =
// "fence")
// ---------------------------------------------------------------------

// one block of 4 units, no unused memory: two processes split it (one
// round each: with two, TLC passed 8M states without ending)
module sawm_split {
  import split_alloc_wm(NP = 2, OPS = 1, NCLS = 3, MEM = 4, INIT_FREE = [2],
                        REQ = Set(0), COUNTED = true, RESTORE_SIZE = true,
                        POP = "fence", KMAX = 10).*
}

// requests of two sizes, so a piece freed by one is split again by another
module sawm_mixed {
  import split_alloc_wm(NP = 2, OPS = 1, NCLS = 3, MEM = 6, INIT_FREE = [2],
                        REQ = Set(0, 1), COUNTED = true, RESTORE_SIZE = true,
                        POP = "fence", KMAX = 10).*
}

// two blocks of the same class on one list: one process pops a block and
// frees it while the other pops, which is all the old pop needed to fail
// (sawm_pop2_plain).  Every request is for that class, so nothing is split.
// With three processes (and with three splitting one block) TLC passed 4M
// to 5M states without ending; three processes are checked only in
// split_alloc.qnt.
module sawm_pop2 {
  import split_alloc_wm(NP = 2, OPS = 1, NCLS = 2, MEM = 4, INIT_FREE = [1, 1],
                        REQ = Set(1), COUNTED = true, RESTORE_SIZE = true,
                        POP = "fence", KMAX = 10).*
}

// nothing free and too little unused memory for everyone
module sawm_nomem {
  import split_alloc_wm(NP = 2, OPS = 1, NCLS = 2, MEM = 3, INIT_FREE = [],
                        REQ = Set(0, 1), COUNTED = true, RESTORE_SIZE = true,
                        POP = "fence", KMAX = 10).*
}

// ---- rule removed: expected to FAIL -----------------------------------

// sawm_pop2_plain with three processes.  In the trace TLC found, the pop
// reads the top from an older head than the counter, then the block's size
// word as its next, and installs the size as the list head
module sawm_pop1_plain {
  import split_alloc_wm(NP = 3, OPS = 1, NCLS = 2, MEM = 4, INIT_FREE = [1, 1],
                        REQ = Set(1), COUNTED = true, RESTORE_SIZE = true,
                        POP = "plain", KMAX = 10).*
}

// sawm_pop2 with the pop's loads plain and no ORDER_READS(): the C before
// the fix
module sawm_pop2_plain {
  import split_alloc_wm(NP = 2, OPS = 1, NCLS = 2, MEM = 4, INIT_FREE = [1, 1],
                        REQ = Set(1), COUNTED = true, RESTORE_SIZE = true,
                        POP = "plain", KMAX = 10).*
}

// no counter: a pop can succeed against a list that changed and changed back
module sawm_aba {
  import split_alloc_wm(NP = 3, OPS = 2, NCLS = 2, MEM = 4, INIT_FREE = [1, 1],
                        REQ = Set(0, 1), COUNTED = false, RESTORE_SIZE = true,
                        POP = "fence", KMAX = 10).*
}

// the popped block's size is not rewritten before it is split
module sawm_no_size {
  import split_alloc_wm(NP = 2, OPS = 1, NCLS = 3, MEM = 8, INIT_FREE = [2, 2],
                        REQ = Set(0), COUNTED = true, RESTORE_SIZE = false,
                        POP = "fence", KMAX = 10).*
}

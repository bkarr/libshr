// -*- mode: Bluespec; -*-
//
// shr_q_head (src/shared_q.c) under ARM weak memory: reading the time and
// unique id of the item at the head of the queue while other threads remove
// items and reuse their data slots.
//
// The FIFO item queue is a list of nodes; HEAD is a dummy node and the first
// item is in the node after it.  A node names a data slot, whose header holds
// the item's time and id (here one word, UID).  fifo_remove reads HEAD_CNT and
// HEAD, ORDER_READS(), TAIL, next_item (the node after HEAD and its data slot),
// ORDER_READS() in remove_front, then DWCAS (HEAD, HEAD_CNT); the remover then
// copies the item and frees its data slot, which an enqueuer may take for a
// new item at once.
//
// shr_q_head reads as fifo_remove does, then the data slot's header, then
// ORDER_READS() and HEAD_CNT and HEAD again: if they are unchanged, no remove
// has taken the item, so its data slot has not been freed, and the header
// read belongs to it.  A header read from a reused slot was written after the
// remove's DWCAS (the slot went through the allocator after the remove), so
// once that write has been read, ORDER_READS() makes the re-read of HEAD_CNT
// see the DWCAS, and the peek starts again.
//
// The claim: every id returned was, at some moment, the id of the first item
// in the queue.  An id read from a reused slot is of an item that is still at
// the tail, or not yet linked, and never was first.
//
// Nodes are not reused here (queue_reuse_wm.qnt checks the reads up to
// next_item, which are fifo_remove's); data slots are, from a pool of DS.
//
// Memory is the view-based model of queue_reuse_wm.qnt (Promising-ARM
// style, no promises): a load whose address comes from an earlier load (the
// node after HEAD, its data slot, the header) is ordered after it, as ARM
// keeps address dependencies.  The C uses ALOAD there as well.  The data slot
// allocator is one word holding the set of free slots as a bitmask, taken
// and given back with a read-modify-write.
//
// Variants:
//   VALIDATE  re-read HEAD_CNT and HEAD after the header (false: trust it)
//   FENCE     ORDER_READS() before that re-read
//
module queue_head_wm {

  const ITEMS: int       // items the enqueuer adds
  const TAKES: int       // items the dequeuer removes
  const PEEKS: int       // peeks
  const DS: int          // data slots
  const KMAX: int
  const VALIDATE: bool
  const FENCE: bool

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    k: int,          // operations done
    g: int, h: int,  // HEAD_CNT and HEAD as read
    n: int,          // node after HEAD
    d: int,          // its data slot
    hv: int, nv: int, dv: int,  // views of h, n and d: a load whose address
                                // comes from one is ordered after it (ARM
                                // keeps address dependencies)
    u: int,          // id read
    t: int,          // tail as read (enqueuer: node being added)
    vrNew: int,
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    fresh: int,                 // next unused node
    procs: int -> Proc,
    firsts: Set[int],           // ghost: ids that have been the first item
    peeked: List[int],          // ghost: ids returned by shr_q_head (0: empty)
    removed: List[int],         // ghost: ids removed
    reused: bool,               // ghost: a data slot was taken a second time
    taken: Set[int],            // ghost: data slots taken so far
    stale: int,
    faults: Set[str],
  }

  pure val ENQ = 0
  pure val DEQ = 1
  pure val PEEK = 2
  pure val PIDS = 0.to(2)
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val NN = ITEMS + 1
  pure val HLO = 1
  pure val HHI = 2
  pure val TLO = 3
  pure val DFREE = 4
  pure def nx(n: int): int = 10 + n
  pure def vl(n: int): int = 30 + n
  pure def uid(d: int): int = 50 + d
  pure val NOLOC = -1
  pure val LOCS: Set[int] = Set(HLO, HHI, TLO, DFREE)
    .union(1.to(NN).map(n => Set(nx(n), vl(n))).flatten())
    .union(1.to(DS).map(d => uid(d)))

  pure def itemId(k: int): int = 100 + k
  pure def bit(d: int): int = 2^d
  pure def has(mask: int, d: int): bool = (mask / bit(d)) % 2 == 1
  pure def lowest(mask: int): int = 1.to(DS).fold(0, (a, d) => if (a == 0 and has(mask, d)) d else a)

  pure def flt(s: State, c: bool, msg: str): State =
    if (c) { ...s, faults: s.faults.union(Set(msg)) } else s
  pure def upd(s: State, p: int, m: Proc): State = { ...s, procs: s.procs.set(p, m) }

  // ---- memory ----

  pure def latest(s: State, x: int): Write = {
    val hh = s.mem.get(x)
    hh[hh.length() - 1]
  }
  pure def now(s: State, x: int): int = latest(s, x).v

  pure def cands(s: State, me: Proc, x: int, va: int): List[Write] = {
    val hh = s.mem.get(x)
    val bound = max2(max2(va, me.vrNew), me.coh.get(x))
    val start = hh.indices().filter(i => hh[i].ts <= bound).fold(0, (a, i) => if (i > a) i else a)
    hh.slice(start, hh.length())
  }

  pure def seen(me: Proc): int = LOCS.fold(me.vrNew, (a, x) => max2(a, me.coh.get(x)))
  pure def fence(me: Proc): Proc = { ...me, vrNew: seen(me) }

  pure def st(s: State, me: Proc, x: int, v: int): { s: State, me: Proc } =
    { s: { ...s, mem: s.mem.set(x, s.mem.get(x).append({ ts: s.clock, v: v })), clock: s.clock + 1 },
      me: { ...me, coh: me.coh.set(x, s.clock) } }

  // DWCAS, CAS and the allocator: acquire + release, on the latest write
  pure def rmw(s: State, me: Proc, x: int, ok: bool, nv: int): { s: State, me: Proc, old: int } = {
    val a = latest(s, x)
    val me1 = { ...me, vrNew: max2(me.vrNew, a.ts), coh: me.coh.set(x, a.ts) }
    if (ok) {
      val w = st(s, me1, x, nv)
      { s: w.s, me: w.me, old: a.v }
    } else { s: s, me: me1, old: a.v }
  }

  // DWCAS on HEAD and HEAD_CNT: both words in one instruction
  pure def dwcasHead(s: State, me: Proc, eh: int, eg: int, nh: int, ng: int)
      : { ok: bool, s: State, me: Proc } = {
    val a = latest(s, HLO)
    val b = latest(s, HHI)
    val me1 = { ...me, vrNew: max2(me.vrNew, max2(a.ts, b.ts)),
                coh: me.coh.set(HLO, max2(me.coh.get(HLO), a.ts)).set(HHI, max2(me.coh.get(HHI), b.ts)) }
    if (a.v == eh and b.v == eg) {
      val t = s.clock
      { ok: true,
        s: { ...s, clock: t + 1,
             mem: s.mem.set(HLO, s.mem.get(HLO).append({ ts: t, v: nh }))
                       .set(HHI, s.mem.get(HHI).append({ ts: t, v: ng })) },
        me: { ...me1, coh: me1.coh.set(HLO, t).set(HHI, t) } }
    } else { ok: false, s: s, me: me1 }
  }

  // ---- what each step loads (plain loads) ----

  // the location the next step loads, and the view of its address
  pure def loadOf(s: State, p: int): (int, int) = {
    val me = s.procs.get(p)
    val pc = me.pc
    if (pc == "Q1" or pc == "P1" or pc == "P8") (HHI, 0)
    else if (pc == "Q2" or pc == "P2" or pc == "P9") (HLO, 0)
    else if (pc == "Q3" or pc == "P3") (TLO, 0)
    else if (pc == "Q4" or pc == "P4") (nx(me.h), me.hv)
    else if (pc == "Q5" or pc == "P5") (if (me.n >= 1 and me.n <= NN) vl(me.n) else NOLOC, me.nv)
    else if (pc == "Q7" or pc == "P6") (if (me.d >= 1 and me.d <= DS) uid(me.d) else NOLOC, me.dv)
    else (NOLOC, 0)
  }

  pure def choices(s: State, p: int): int = {
    val l = loadOf(s, p)
    if (l._1 == NOLOC) 1 else cands(s, s.procs.get(p), l._1, l._2).length()
  }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    // the enqueuer waits for a free data slot; the dequeuer for an item
    pc != "end" and (pc == "E1" implies now(s, DFREE) != 0)
      and (pc == "Q1" implies now(s, HLO) != now(s, TLO))
  }

  pure def again(me: Proc, pc: str): Proc =
    { ...me, pc: pc, g: 0, h: 0, n: 0, d: 0, u: 0, hv: 0, nv: 0, dv: 0 }

  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val l = loadOf(s, p)
    val ld = l._1
    val isLoad = ld != NOLOC
    val cs = if (isLoad) cands(s, me0, ld, l._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    // the view of the value loaded: what a load whose address depends on it
    // is ordered after
    val vw = max2(max2(l._2, me0.vrNew), w.ts)
    val me = if (isLoad) { ...me0, coh: me0.coh.set(ld, max2(me0.coh.get(ld), vw)) } else me0
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    // ================= enqueue (one thread) =================
    if (pc == "E1") {
      // take a data slot
      val mask = now(s, DFREE)
      val d = lowest(mask)
      val r = rmw(s, me, DFREE, true, mask - bit(d))
      { ...r.s, reused: r.s.reused or s.taken.contains(d), taken: s.taken.union(Set(d)) }
        .upd(p, { ...r.me, pc: "E2", d: d })
    }
    else if (pc == "E2") {
      // write its header, then a fresh node naming it, last in the list
      val n = s.fresh
      val a = st(s, me, uid(me.d), itemId(me.k))
      val b = st(a.s, a.me, nx(n), n)
      val c = st(b.s, b.me, vl(n), me.d)
      { ...c.s, fresh: n + 1 }.upd(p, { ...c.me, pc: "E3", t: n })
    }
    else if (pc == "E3") {
      // link it after the tail (DWCAS on the tail node's next), then TAIL
      val tl = now(s, TLO)
      val a = rmw(s, me, nx(tl), true, me.t)
      val b = rmw(a.s, a.me, TLO, true, me.t)
      val n = me.k + 1
      b.s.upd(p, { ...again(b.me, if (n == ITEMS) "end" else "E1"), k: n })
    }

    // ================= fifo_remove (one thread) =================
    else if (pc == "Q1")
      s0.upd(p, { ...me, pc: "Q2", g: v })
    else if (pc == "Q2")
      s0.upd(p, { ...fence({ ...me, h: v, hv: vw }), pc: "Q3" })
    else if (pc == "Q3")
      s0.upd(p, if (me.h == v) again(me, "Q1") else { ...me, pc: "Q4" })
    else if (pc == "Q4")
      s0.upd(p, if (v == me.h or v == 0) again(me, "Q1") else { ...me, pc: "Q5", n: v, nv: vw })
    else if (pc == "Q5")
      s0.upd(p, if (v == 0) again(me, "Q1") else { ...fence({ ...me, d: v, dv: vw }), pc: "Q6" })
    else if (pc == "Q6") {
      val r = dwcasHead(s, me, me.h, me.g, me.n, me.g + 1)
      r.s.upd(p, if (r.ok) { ...r.me, pc: "Q7" } else again(r.me, "Q1"))
    }
    else if (pc == "Q7")
      // copy the item
      { ...s0, removed: s0.removed.append(v) }.upd(p, { ...me, pc: "Q8", u: v })
    else if (pc == "Q8") {
      // free its data slot
      val mask = now(s, DFREE)
      val r = rmw(s, me, DFREE, true, mask + bit(me.d))
      val n = me.k + 1
      r.s.flt(has(mask, me.d), "data slot freed twice")
        .upd(p, { ...again(r.me, if (n == TAKES) "end" else "Q1"), k: n })
    }

    // ================= shr_q_head =================
    else if (pc == "P1")
      s0.upd(p, { ...me, pc: "P2", g: v })
    else if (pc == "P2")
      s0.upd(p, { ...fence({ ...me, h: v, hv: vw }), pc: "P3" })
    else if (pc == "P3")
      if (me.h == v) {
        // empty
        val n = me.k + 1
        { ...s0, peeked: s0.peeked.append(0) }
          .upd(p, { ...again(me, if (n == PEEKS) "end" else "P1"), k: n })
      } else s0.upd(p, { ...me, pc: "P4" })
    else if (pc == "P4")
      s0.upd(p, if (v == me.h or v == 0) again(me, "P1") else { ...me, pc: "P5", n: v, nv: vw })
    else if (pc == "P5")
      s0.upd(p, if (v == 0) again(me, "P1") else { ...me, pc: "P6", d: v, dv: vw })
    else if (pc == "P6") {
      // the header: time and id
      val m = { ...me, u: v }
      s0.upd(p, if (not(VALIDATE)) { ...m, pc: "PR" }
                else { ...(if (FENCE) fence(m) else m), pc: "P8" })
    }
    else if (pc == "P8")
      s0.upd(p, if (v == me.g) { ...me, pc: "P9" } else again(me, "P1"))
    else if (pc == "P9")
      s0.upd(p, if (v == me.h) { ...me, pc: "PR" } else again(me, "P1"))
    else if (pc == "PR") {
      val n = me.k + 1
      { ...s, peeked: s.peeked.append(me.u) }
        .flt(not(s.firsts.contains(me.u)), "returned an id that was never the first item's")
        .upd(p, { ...again(me, if (n == PEEKS) "end" else "P1"), k: n })
    }
    else s
  }

  // after every step: the id of the first item, if any, has been first
  pure def observe(s: State): State = {
    val h = now(s, HLO)
    val n = now(s, nx(h))
    if (n == h or n == 0) s
    else {
      val d = now(s, vl(n))
      if (d < 1 or d > DS) s else { ...s, firsts: s.firsts.union(Set(now(s, uid(d)))) }
    }
  }

  // ---- state reduction (as in map_defer_wm.qnt) ----

  pure def floorOf(s: State, x: int): int = {
    val live = PIDS.filter(p => s.procs.get(p).pc != "end")
    live.fold(s.clock, (a, p) => {
      val m = s.procs.get(p)
      min2(a, max2(m.vrNew, m.coh.get(x))) })
  }

  pure def prune(s: State, x: int): List[Write] = {
    val hh = s.mem.get(x)
    val f = floorOf(s, x)
    val start = hh.indices().filter(i => hh[i].ts <= f).fold(0, (a, i) => if (i > a) i else a)
    hh.slice(start, hh.length())
  }

  pure def canon(s: State): State = {
    val mem1 = LOCS.mapBy(x => prune(s, x))
    val tss = LOCS.fold(Set(), (a, x) => a.union(mem1.get(x).foldl(Set(), (b, w) => b.union(Set(w.ts)))))
    def r(v: int): int = tss.filter(t => t <= v).size()
    { ...s,
      mem: LOCS.mapBy(x => mem1.get(x).foldl([], (l, w) => l.append({ ts: r(w.ts), v: w.v }))),
      clock: tss.size() + 1,
      procs: PIDS.mapBy(p => {
        val m = s.procs.get(p)
        { ...m, vrNew: r(m.vrNew), hv: r(m.hv), nv: r(m.nv), dv: r(m.dv),
                coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  // ====================== state machine ======================

  var s: State

  // node 1 is the dummy head, pointing at itself; every data slot is free
  pure def initVal(x: int): int =
    if (x == HLO or x == TLO or x == nx(1)) 1
    else if (x == DFREE) 1.to(DS).fold(0, (a, d) => a + bit(d))
    else 0

  action init = {
    s' = {
      mem: LOCS.mapBy(x => [{ ts: 0, v: initVal(x) }]),
      clock: 1,
      fresh: 2,
      procs: PIDS.mapBy(p => {
        pc: if (p == ENQ) "E1" else if (p == DEQ) (if (TAKES > 0) "Q1" else "end")
            else (if (PEEKS > 0) "P1" else "end"),
        k: 0, g: 0, h: 0, n: 0, d: 0, u: 0, t: 0, hv: 0, nv: 0, dv: 0, vrNew: 0, coh: LOCS.mapBy(x => 0) }),
      firsts: Set(),
      peeked: [],
      removed: [],
      reused: false,
      taken: Set(),
      stale: 0,
      faults: Set(),
    }
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet k = oneOf(0.to(KMAX))
      all {
        canStep(s, p),
        k < choices(s, p),
        val nx1 = advance(s, p, k)
        s' = canon(observe(if (k < choices(s, p) - 1) { ...nx1, stale: 1 } else nx1)),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  val noFault = s.faults == Set()

  /// items are removed in the order they were added, each once
  val fifo = s.removed.indices().forall(i => s.removed[i] == itemId(i))

  val safety = and { noFault, fifo }

  // witnesses, expected to be VIOLATED
  val neverReused = not(s.reused)
  val neverPeeked = s.peeked.foldl(true, (a, u) => a and u == 0)
  val neverStale = s.stale == 0
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// three items through two data slots, so the third reuses the first's slot,
// against two removes and two peeks
module qhw_reuse {
  import queue_head_wm(ITEMS = 3, TAKES = 2, PEEKS = 2, DS = 2, KMAX = 8,
                       VALIDATE = true, FENCE = true).*
}

// one peek: each peek starts afresh, so one is enough for the claim
module qhw_reuse1 {
  import queue_head_wm(ITEMS = 3, TAKES = 2, PEEKS = 1, DS = 2, KMAX = 8,
                       VALIDATE = true, FENCE = true).*
}

// ---- variants, expected to FAIL ----

// the header is trusted without re-reading HEAD_CNT and HEAD
module qhw_reuse_no_validate {
  import queue_head_wm(ITEMS = 3, TAKES = 2, PEEKS = 2, DS = 2, KMAX = 8,
                       VALIDATE = false, FENCE = true).*
}

// HEAD_CNT and HEAD re-read without ORDER_READS() first
module qhw_reuse_no_fence {
  import queue_head_wm(ITEMS = 3, TAKES = 2, PEEKS = 2, DS = 2, KMAX = 8,
                       VALIDATE = true, FENCE = false).*
}

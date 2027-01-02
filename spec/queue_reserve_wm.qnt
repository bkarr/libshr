// -*- mode: Bluespec; -*-
//
// reserve_buffer (src/shared_q.c) under ARM weak memory: a remove reads the
// size of the first item while the item is still on its list, makes its buffer
// large enough, and only then takes the item off.
//
// Another remove may take the item at any moment, and its data slot be freed
// and used for the next item.  free_data_slots writes a link over DATA_SLOTS,
// the first word of the header; VEC_CNT stays until the slot is used again.  So
// what is read may be a link, or the one word of one item and the other of
// another.
//
// The steps of a remove, each load its own (fifo_remove; lifo_remove has the
// stack's head for HEAD and no TAIL, and the item in the top node itself):
//
//   r1-r5   HEAD_CNT, HEAD, ORDER_READS(), TAIL, the node after HEAD, its data
//           slot
//   h1, h2  DATA_SLOTS and VEC_CNT (ALOAD), then ORDER_READS()
//   c2, c1  HEAD and then HEAD_CNT again (ALOAD): if either has changed, try
//           again.  In this order: r1 and r2 may have read a new HEAD_CNT and
//           an older HEAD, and if HEAD_CNT is looked at first, the same node may
//           come back to the head between the two looks (CNT_FIRST)
//   b1      make the buffer large enough for what was read, or give up with
//           SH_ERR_NOMEM; the item is still on its list
//   f1, f2  remove_front: ORDER_READS(), TAIL, next (remove_top: next)
//   f3      DWCAS of (HEAD, HEAD_CNT); the node is freed
//   d1      the item is copied to the buffer and its data slot freed
//
// The claims:
//
//   sized     a buffer is only ever made, or SH_ERR_NOMEM returned, for the
//             size of an item that has been the first
//   fits      a remove that succeeds has made its buffer for the item it took,
//             so copying it does not write past the end
//   order     and it took the first item
//
// The adder is one thread, each of its operations on the list one step: only
// the removes are under test.  Nodes and data slots are both reused, from pools
// that are bitmasks changed by RMW.  Memory is the view-based model of
// queue_reuse_wm.qnt (Promising-ARM style, no promises).
//
// Switches:
//   LIFO      the adaptive LIFO stack, else the item queue
//   ACQ       ALOAD in h1, h2 and ORDER_READS() after them; false: plain loads
//   CNT       c1, read HEAD_CNT again
//   HD        c2, read HEAD again
//   CNT_FIRST c1 before c2
//
module queue_reserve_wm {

  const ITEMS: int            // items added
  const TAKES: int -> int     // items each remover takes
  const NR: int               // removers, 1..NR; 0 adds
  const DS: int               // data slots
  const NN: int               // nodes
  const KMAX: int
  const LIFO: bool
  const ACQ: bool
  const CNT: bool
  const HD: bool
  const CNT_FIRST: bool

  type Write = { ts: int, v: int }
  type Proc = {
    pc: str, k: int,
    g: int, h: int, hv: int,        // HEAD_CNT, HEAD and its view
    n: int, nv: int, d: int, dv: int,   // node with the item, its data slot
    x: int, y: int,                 // DATA_SLOTS and VEC_CNT as read
    nxt: int,
    vrNew: int, coh: int -> int,
  }
  type State = {
    mem: int -> List[Write], clock: int, procs: int -> Proc,
    order: List[int],               // ghost: items on the list, first to go first
    firsts: Set[int],               // ghost: items that have been the first
    used: Set[int], usedn: Set[int],
    reused: bool, renode: bool, stale: bool, retried: bool,
    faults: Set[str],
  }

  pure val PIDS = 0.to(NR)
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val HLO = 1
  pure val HHI = 2
  pure val TLO = 3
  pure val DFREE = 4
  pure val NFREE = 5
  pure def nx(n: int): int = 10 + n
  pure def vl(n: int): int = 20 + n
  pure def sl(d: int): int = 30 + d
  pure def vc(d: int): int = 40 + d
  pure val NOLOC = -1
  pure val LOCS: Set[int] = 1.to(5)
    .union(1.to(NN).map(n => Set(nx(n), vl(n))).flatten())
    .union(1.to(DS).map(d => Set(sl(d), vc(d))).flatten())

  // the header of item i: its words name it
  pure def slots(i: int): int = 100 + i
  pure def vcnt(i: int): int = 200 + i

  pure def bit(d: int): int = 2^d
  pure def has(mask: int, d: int): bool = (mask / bit(d)) % 2 == 1
  pure def lowest(mask: int, n: int): int =
    1.to(n).fold(0, (a, d) => if (has(mask, d) and (a == 0 or d < a)) d else a)

  pure def flt(s: State, c: bool, m: str): State =
    if (c) { ...s, faults: s.faults.union(Set(m)) } else s
  pure def upd(s: State, p: int, m: Proc): State = { ...s, procs: s.procs.set(p, m) }

  // ---- memory ----

  pure def latest(s: State, x: int): Write = {
    val h = s.mem.get(x)
    h[h.length() - 1]
  }
  pure def now(s: State, x: int): int = latest(s, x).v

  pure def cands(s: State, me: Proc, x: int, va: int): List[Write] = {
    val h = s.mem.get(x)
    val bound = max2(max2(va, me.vrNew), me.coh.get(x))
    val start = h.indices().filter(i => h[i].ts <= bound).fold(0, (a, i) => if (i > a) i else a)
    h.slice(start, h.length())
  }

  pure def seen(me: Proc): int = LOCS.fold(me.vrNew, (a, x) => max2(a, me.coh.get(x)))
  pure def fence(me: Proc): Proc = { ...me, vrNew: seen(me) }

  pure def stores(s: State, me: Proc, ws: List[(int, int)]): { s: State, me: Proc } =
    ws.foldl({ s: s, me: me }, (a, w) =>
      { s: { ...a.s, mem: a.s.mem.set(w._1, a.s.mem.get(w._1).append({ ts: a.s.clock, v: w._2 })),
             clock: a.s.clock + 1 },
        me: { ...a.me, coh: a.me.coh.set(w._1, a.s.clock) } })

  pure def rmw(s: State, me: Proc, x: int, nv: int): { s: State, me: Proc } =
    stores(s, { ...me, vrNew: max2(me.vrNew, latest(s, x).ts) }, [(x, nv)])

  // DWCAS of (HEAD, HEAD_CNT): both words in one instruction
  pure def dwcas(s: State, me: Proc, eLo: int, eHi: int, nLo: int, nHi: int)
      : { ok: bool, s: State, me: Proc } = {
    val a = latest(s, HLO)
    val b = latest(s, HHI)
    val me1 = { ...me, vrNew: max2(me.vrNew, max2(a.ts, b.ts)),
                coh: me.coh.set(HLO, max2(me.coh.get(HLO), a.ts)).set(HHI, max2(me.coh.get(HHI), b.ts)) }
    if (a.v == eLo and b.v == eHi) {
      val t = s.clock
      { ok: true,
        s: { ...s, clock: t + 1,
             mem: s.mem.set(HLO, s.mem.get(HLO).append({ ts: t, v: nLo }))
                       .set(HHI, s.mem.get(HHI).append({ ts: t, v: nHi })) },
        me: { ...me1, coh: me1.coh.set(HLO, t).set(HHI, t) } }
    } else { ok: false, s: s, me: me1 }
  }

  // ---- what each step loads: location, view of its address, is it an ALOAD ----

  pure def loadOf(me: Proc): (int, int, bool) = {
    val pc = me.pc
    pure def node(n: int, l: int): int = if (n < 1 or n > NN) NOLOC else l
    pure def data(d: int, l: int): int = if (d < 1 or d > DS) NOLOC else l
    if (pc == "r1") (HHI, 0, false)
    else if (pc == "r2") (HLO, 0, false)
    else if (pc == "r3" or pc == "f1") (TLO, 0, false)
    else if (pc == "r4" or pc == "f2") (node(me.h, nx(me.h)), me.hv, false)
    else if (pc == "r5") (node(me.n, vl(me.n)), me.nv, false)
    else if (pc == "h1") (data(me.d, sl(me.d)), me.dv, ACQ)
    else if (pc == "h2") (data(me.d, vc(me.d)), me.dv, ACQ)
    else if (pc == "c1") (HHI, 0, true)
    else if (pc == "c2") (HLO, 0, true)
    else (NOLOC, 0, false)
  }

  pure def choices(s: State, p: int): int = {
    val l = loadOf(s.procs.get(p))
    if (l._1 == NOLOC) 1 else cands(s, s.procs.get(p), l._1, l._2).length()
  }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    and {
      pc != "done",
      pc == "a1" implies (now(s, DFREE) > 0 and now(s, NFREE) > 0),
      pc == "r1" implies s.order != [],     // it would sleep
    }
  }

  pure def clear(me: Proc, pc: str): Proc =
    { ...me, pc: pc, g: 0, h: 0, hv: 0, n: 0, nv: 0, d: 0, dv: 0, x: 0, y: 0, nxt: 0 }

  // the step after the header, after c1 and after c2
  pure val AFTER_CNT = if (CNT_FIRST and HD) "c2" else "b1"
  pure val AFTER_HD = if (not(CNT_FIRST) and CNT) "c1" else "b1"
  pure val AFTER_HEADER = if (HD and not(CNT and CNT_FIRST)) "c2" else if (CNT) "c1" else "b1"

  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val ld = loadOf(me0)
    val isLoad = ld._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, ld._1, ld._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    val vw = max2(max2(ld._2, me0.vrNew), w.ts)
    val me = if (isLoad) { ...me0, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)),
                                   vrNew: if (ld._3) vw else me0.vrNew } else me0
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")
    val again = { ...s0, retried: true }.upd(p, clear(me, "r1"))

    // ================= add =================
    if (pc == "a1") {
      // a data slot and its header, and a node that names it
      val d = lowest(now(s, DFREE), DS)
      val n = lowest(now(s, NFREE), NN)
      val i = me.k + 1
      val a = rmw(s, me, DFREE, now(s, DFREE) - bit(d))
      val b = rmw(a.s, a.me, NFREE, now(s, NFREE) - bit(n))
      val c = stores(b.s, b.me, [(sl(d), slots(i)), (vc(d), vcnt(i)), (vl(n), d), (nx(n), n)])
      { ...c.s, reused: s.reused or s.used.contains(d), used: s.used.union(Set(d)),
                renode: s.renode or s.usedn.contains(n), usedn: s.usedn.union(Set(n)) }
        .upd(p, { ...c.me, pc: "a2", n: n })
    }
    else if (pc == "a2") {
      val i = me.k + 1
      val r =
        if (LIFO) {
          val t = now(s, HLO)
          val b = stores(s, me, [(nx(me.n), t)])
          val c = dwcas(b.s, b.me, t, now(s, HHI), me.n, now(s, HHI) + 1)
          { s: c.s, me: c.me }
        } else {
          val b = rmw(s, me, nx(now(s, TLO)), me.n)
          rmw(b.s, b.me, TLO, me.n)
        }
      { ...r.s, order: if (LIFO) [i].concat(s.order) else s.order.append(i) }
        .upd(p, { ...clear(r.me, if (i == ITEMS) "done" else "a1"), k: i })
    }

    // ================= remove =================
    else if (pc == "r1") s0.upd(p, { ...me, pc: "r2", g: v })
    else if (pc == "r2")
      if (LIFO and v == 0) again
      else if (LIFO) s0.upd(p, { ...fence({ ...me, h: v, hv: vw, n: v, nv: vw }), pc: "r5" })
      else s0.upd(p, { ...fence({ ...me, h: v, hv: vw }), pc: "r3" })
    else if (pc == "r3") if (v == me.h) again else s0.upd(p, { ...me, pc: "r4" })
    else if (pc == "r4")
      if (v == 0 or v == me.h) again else s0.upd(p, { ...me, pc: "r5", n: v, nv: vw })
    else if (pc == "r5")
      if (v == 0) again else s0.upd(p, { ...me, pc: "h1", d: v, dv: vw })
    // ---- reserve_buffer ----
    else if (pc == "h1") s0.upd(p, { ...me, pc: "h2", x: v })
    else if (pc == "h2") {
      val m = { ...me, y: v }
      s0.upd(p, { ...(if (ACQ) fence(m) else m), pc: AFTER_HEADER })
    }
    else if (pc == "c1")
      if (v != me.g) again else s0.upd(p, { ...me, pc: AFTER_CNT })
    else if (pc == "c2")
      if (v != me.h) again else s0.upd(p, { ...me, pc: AFTER_HD })
    else if (pc == "b1")
      s0.flt(not(s.firsts.exists(i => me.x == slots(i) and me.y == vcnt(i))),
             "a buffer for what was never the first item")
        .upd(p, { ...fence(me), pc: if (LIFO) "f2" else "f1" })
    // ---- remove_front, remove_top ----
    else if (pc == "f1") if (v == me.h) again else s0.upd(p, { ...me, pc: "f2" })
    else if (pc == "f2")
      if (not(LIFO) and v == me.h) again else s0.upd(p, { ...me, pc: "f3", nxt: v })
    else if (pc == "f3") {
      val r = dwcas(s, me, me.h, me.g, me.nxt, me.g + 1)
      if (not(r.ok)) { ...r.s, retried: true }.upd(p, clear(r.me, "r1"))
      else {
        val z = stores(r.s, r.me, [(nx(me.h), 0), (vl(me.h), 0)])
        val f = rmw(z.s, z.me, NFREE, now(s, NFREE) + bit(me.h))
        { ...f.s, order: if (s.order == []) [] else s.order.tail() }
          .flt(s.order == [] or now(s, sl(me.d)) != slots(s.order[0]), "not the first item")
          .flt(now(s, sl(me.d)) != me.x or now(s, vc(me.d)) != me.y,
               "the buffer was made for another item")
          .upd(p, { ...clear(f.me, "d1"), d: me.d })
      }
    }
    else if (pc == "d1") {
      val z = stores(s, me, [(sl(me.d), 0)])
      val r = rmw(z.s, z.me, DFREE, now(s, DFREE) + bit(me.d))
      r.s.flt(has(now(s, DFREE), me.d), "data slot freed twice")
        .upd(p, { ...clear(r.me, if (me.k + 1 == TAKES.get(p)) "done" else "r1"), k: me.k + 1 })
    }
    else s
  }

  pure def observe(s: State): State =
    if (s.order == []) s else { ...s, firsts: s.firsts.union(Set(s.order[0])) }

  // ---- state reduction, as in queue_reuse_wm.qnt ----

  pure def prune(s: State, x: int): List[Write] = {
    val h = s.mem.get(x)
    val f = PIDS.filter(p => s.procs.get(p).pc != "done").fold(s.clock, (a, p) =>
      min2(a, max2(s.procs.get(p).vrNew, s.procs.get(p).coh.get(x))))
    val start = h.indices().filter(i => h[i].ts <= f).fold(0, (a, i) => if (i > a) i else a)
    h.slice(start, h.length())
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
        if (m.pc == "done") { ...clear(m, "done"), vrNew: 0, coh: LOCS.mapBy(x => 0) }
        else { ...m, vrNew: r(m.vrNew), hv: r(m.hv), nv: r(m.nv), dv: r(m.dv),
                     coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  // ====================== state machine ======================

  var s: State

  // the queue starts with the dummy, node 1, which points at itself
  pure def initial(x: int): int =
    if (not(LIFO) and Set(HLO, TLO, nx(1)).contains(x)) 1
    else if (x == HHI) 1
    else if (x == DFREE) 1.to(DS).fold(0, (a, d) => a + bit(d))
    else if (x == NFREE) (if (LIFO) 1 else 2).to(NN).fold(0, (a, n) => a + bit(n))
    else 0

  action init = s' = {
    mem: LOCS.mapBy(x => [{ ts: 1, v: initial(x) }]), clock: 2,
    procs: PIDS.mapBy(p => {
      pc: if (p == 0) "a1" else "r1", k: 0, g: 0, h: 0, hv: 0, n: 0, nv: 0, d: 0, dv: 0,
      x: 0, y: 0, nxt: 0, vrNew: 1, coh: LOCS.mapBy(x => 1) }),
    order: [], firsts: Set(), used: Set(), usedn: if (LIFO) Set() else Set(1),
    reused: false, renode: false, stale: false, retried: false, faults: Set(),
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet k = oneOf(0.to(KMAX))
      all {
        canStep(s, p),
        k < choices(s, p),
        val n = advance(s, p, k)
        s' = canon(observe(if (k < choices(s, p) - 1) { ...n, stale: true } else n)),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  val noFault = s.faults == Set()

  /// When nothing moves, every item has been taken.
  val allTaken = quiescent implies PIDS.forall(p => s.procs.get(p).pc == "done")

  val safety = and { noFault, allTaken }

  // must be violated, or the configuration shows nothing
  val neverReused = not(s.reused)
  val neverNodeReused = not(s.renode)
  val neverStale = not(s.stale)
  val neverRetried = not(s.retried)
}

// ---- the code ----
// two removes beside three adds; the third add uses a data slot again, and a node
module qrs_fifo {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 2, NN = 3, KMAX = 8,
    LIFO = false, ACQ = true, CNT = true, HD = true, CNT_FIRST = false).* }
module qrs_lifo {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 2, NN = 2, KMAX = 8,
    LIFO = true, ACQ = true, CNT = true, HD = true, CNT_FIRST = false).* }
// one data slot: each add uses it again
module qrs_fifo_1ds {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 2, KMAX = 8,
    LIFO = false, ACQ = true, CNT = true, HD = true, CNT_FIRST = false).* }
module qrs_lifo_1ds {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 1, KMAX = 8,
    LIFO = true, ACQ = true, CNT = true, HD = true, CNT_FIRST = false).* }

// ---- something removed ----
module qrs_fifo_plain {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 2, KMAX = 8,
    LIFO = false, ACQ = false, CNT = true, HD = true, CNT_FIRST = false).* }
module qrs_lifo_plain {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 1, KMAX = 8,
    LIFO = true, ACQ = false, CNT = true, HD = true, CNT_FIRST = false).* }
// HEAD_CNT is read again before HEAD
module qrs_fifo_cnt_first {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 2, KMAX = 8,
    LIFO = false, ACQ = true, CNT = true, HD = true, CNT_FIRST = true).* }
module qrs_lifo_cnt_first {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 1, KMAX = 8,
    LIFO = true, ACQ = true, CNT = true, HD = true, CNT_FIRST = true).* }
// HEAD_CNT is read again, but not HEAD
module qrs_fifo_cnt_only {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 2, NN = 3, KMAX = 8,
    LIFO = false, ACQ = true, CNT = true, HD = false, CNT_FIRST = false).* }
module qrs_lifo_cnt_only {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 2, NN = 2, KMAX = 8,
    LIFO = true, ACQ = true, CNT = true, HD = false, CNT_FIRST = false).* }
// HEAD is read again, but not HEAD_CNT: a node may be back at the head
module qrs_fifo_head_only {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 2, KMAX = 8,
    LIFO = false, ACQ = true, CNT = false, HD = true, CNT_FIRST = false).* }
module qrs_lifo_head_only {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 1, KMAX = 8,
    LIFO = true, ACQ = true, CNT = false, HD = true, CNT_FIRST = false).* }
// believed at once
module qrs_fifo_no_check {
  import queue_reserve_wm(ITEMS = 3, TAKES = Map(1 -> 1, 2 -> 2), NR = 2, DS = 1, NN = 2, KMAX = 8,
    LIFO = false, ACQ = true, CNT = false, HD = false, CNT_FIRST = false).* }

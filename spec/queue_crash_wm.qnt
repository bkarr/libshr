// -*- mode: Bluespec; -*-
//
// The protocol of queue_crash.qnt (rules C1-C5) under ARM weak memory.
//
// Kept (src/shared_q.c), each load its own step:
//
//   fifo_add          TAIL, TAIL_CNT, last[ next ], last[ SEQ ], HEAD_CNT; if
//                     full, TAIL and TAIL_CNT again; own SEQ, linking DWCAS,
//                     DWCAS of TAIL
//   help_tail         TAIL, TAIL_CNT, last[ next ], last[ gen ], DWCAS of TAIL
//   confirmed_empty   HEAD_CNT, HEAD, ORDER_READS(), TAIL, help_tail,
//                     ORDER_READS(), HEAD_CNT
//   fifo_remove       HEAD_CNT, HEAD, ORDER_READS(), TAIL, next node, its
//                     value; remove_front: ORDER_READS(), TAIL, next, DWCAS
//   queue_depth       HEAD_CNT, TAIL_CNT, TAIL, last[ SEQ ], last[ next ],
//                     ORDER_READS(), then the first three again
//   the semaphores    a token is taken, if there is one, before the look;
//                     posts come after the list operation; both are RMWs
//
// Left out: the stack; add_item's look at queue_depth before it copies the
// item (fifo_add decides); the plain HEAD / TAIL comparison in deq(), whose two
// outcomes both read again.  The node allocator is one word, a bitmask of free
// nodes changed by RMW, so a node freed is reused at once.
//
// Memory is the view-based model of queue_reuse_wm.qnt (Promising-ARM style,
// no promises).  An ALOAD raises vrNew to the write it read; a plain load does
// not.  A load through an address read earlier is ordered after that read.
//
// Processes: 0..NP-1 add, then NC that remove, then NK that call shr_q_count.
//
// Switches:
//   ACQ       ALOAD and ORDER_READS() where the C has them in the new code
//             (fifo_add, help_tail, confirmed_empty, queue_depth); false: plain
//   VALIDATE  queue_depth reads HEAD_CNT and TAIL again
//   HELP      confirmed_empty looks behind TAIL
//   SAME      and takes "empty" only from the node that HEAD named
//
module queue_crash_wm {

  const NP: int
  const NC: int
  const NK: int
  const ITEMS: int            // per producer
  const COUNTS: int           // calls per counter
  const NODES: int
  const MAXDEPTH: int
  const CRASHABLE: Set[int]
  const KMAX: int
  const ACQ: bool
  const VALIDATE: bool
  const HELP: bool
  const SAME: bool

  type Write = { ts: int, v: int }
  type Proc = {
    pc: str, k: int, ret: str,
    node: int, g: int,              // node being added, its generation
    ref: int, refv: int, gen: int,  // head or tail as read, view of the slot
    nxt: int, nxtv: int, x: int, y: int,
    vrNew: int, coh: int -> int,
  }
  type State = {
    mem: int -> List[Write], clock: int, procs: int -> Proc,
    linked: int, removed: int, order: List[int],   // order: items on the list
    was: Set[(int, int)],     // (removed, linked) so far, kept for a counter
    crashed: bool, stale: bool, reused: bool, faults: Set[str],
  }

  pure val PIDS = 0.to(NP + NC + NK - 1)
  pure def isP(p: int): bool = p < NP
  pure def isC(p: int): bool = p >= NP and p < NP + NC
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val ID = 0
  pure val DSEM = 1
  pure val ESEM = 2
  pure val HLO = 3
  pure val HHI = 4
  pure val TLO = 5
  pure val THI = 6
  pure val FREE = 7
  pure def nx(n: int): int = 10 * n
  pure def gn(n: int): int = 10 * n + 1
  pure def sq(n: int): int = 10 * n + 2
  pure def vl(n: int): int = 10 * n + 3
  pure val NOLOC = -1
  pure val LOCS: Set[int] =
    0.to(7).union(1.to(NODES).map(n => Set(nx(n), gn(n), sq(n), vl(n))).flatten())

  pure def itemId(p: int, k: int): int = (p + 1) * 100 + k
  pure def bad(n: int): bool = n < 1 or n > NODES
  pure def bit(d: int): int = 2^d
  pure def has(mask: int, d: int): bool = (mask / bit(d)) % 2 == 1
  pure def lowest(mask: int): int =
    1.to(NODES).fold(0, (a, d) => if (has(mask, d) and (a == 0 or d < a)) d else a)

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

  // the next of the node that HEAD named, by the last write that me has seen
  pure def knownNext(s: State, me: Proc): int =
    s.mem.get(nx(me.y)).foldl(0, (a, w) => if (w.ts <= me.vrNew) w.v else a)

  pure def seen(me: Proc): int = LOCS.fold(me.vrNew, (a, x) => max2(a, me.coh.get(x)))
  pure def fence(me: Proc): Proc = { ...me, vrNew: seen(me) }
  pure def nfence(me: Proc): Proc = if (ACQ) fence(me) else me   // in the new code

  pure def stores(s: State, me: Proc, ws: List[(int, int)]): { s: State, me: Proc } =
    ws.foldl({ s: s, me: me }, (a, w) =>
      { s: { ...a.s, mem: a.s.mem.set(w._1, a.s.mem.get(w._1).append({ ts: a.s.clock, v: w._2 })),
             clock: a.s.clock + 1 },
        me: { ...a.me, coh: a.me.coh.set(w._1, a.s.clock) } })

  pure def rmw(s: State, me: Proc, x: int, nv: int): { s: State, me: Proc } =
    stores(s, { ...me, vrNew: max2(me.vrNew, latest(s, x).ts) }, [(x, nv)])

  pure def dwcas(s: State, me: Proc, lo: int, hi: int, eLo: int, eHi: int, nLo: int, nHi: int)
      : { ok: bool, s: State, me: Proc } = {
    val a = latest(s, lo)
    val b = latest(s, hi)
    val me1 = { ...me, vrNew: max2(me.vrNew, max2(a.ts, b.ts)),
                coh: me.coh.set(lo, max2(me.coh.get(lo), a.ts)).set(hi, max2(me.coh.get(hi), b.ts)) }
    if (a.v == eLo and b.v == eHi) {
      val t = s.clock
      { ok: true,
        s: { ...s, clock: t + 1,
             mem: s.mem.set(lo, s.mem.get(lo).append({ ts: t, v: nLo }))
                       .set(hi, s.mem.get(hi).append({ ts: t, v: nHi })) },
        me: { ...me1, coh: me1.coh.set(lo, t).set(hi, t) } }
    } else { ok: false, s: s, me: me1 }
  }

  // sem_trywait: a failed one orders nothing
  pure def trytake(s: State, me: Proc, x: int): { s: State, me: Proc } =
    if (now(s, x) > 0) rmw(s, me, x, now(s, x) - 1) else { s: s, me: me }

  // ---- what each step loads: location, view of its address, is it an ALOAD ----

  pure def loadOf(me: Proc): (int, int, bool) = {
    val pc = me.pc
    pure def at(n: int, l: int): int = if (bad(n)) NOLOC else l
    if (Set("a1", "h1", "c3", "a5", "q3", "q8").contains(pc)) (TLO, 0, ACQ)
    else if (Set("a2", "h2", "a6", "q2", "q7").contains(pc)) (THI, 0, ACQ)
    else if (Set("a3", "h3", "q5").contains(pc)) (at(me.ref, nx(me.ref)), me.refv, ACQ)
    else if (pc == "h4") (at(me.ref, gn(me.ref)), me.refv, ACQ)
    else if (pc == "a4" or pc == "q4") (at(me.ref, sq(me.ref)), me.refv, ACQ)
    else if (Set("a4h", "c1", "c5", "q1", "q6").contains(pc)) (HHI, 0, ACQ)
    else if (pc == "c2") (HLO, 0, ACQ)
    // fifo_remove and remove_front, as they were: plain
    else if (pc == "r1") (HHI, 0, false)
    else if (pc == "r2") (HLO, 0, false)
    else if (pc == "r3" or pc == "f1") (TLO, 0, false)
    else if (pc == "r4" or pc == "f2") (at(me.ref, nx(me.ref)), me.refv, false)
    else if (pc == "r5") (at(me.nxt, vl(me.nxt)), me.nxtv, false)
    else (NOLOC, 0, false)
  }

  pure def choices(s: State, p: int): int = {
    val l = loadOf(s.procs.get(p))
    if (l._1 == NOLOC) 1 else cands(s, s.procs.get(p), l._1, l._2).length()
  }

  pure def depth(s: State): int = s.linked - s.removed

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    and {
      pc != "done", pc != "dead",
      pc == "wz" implies or { now(s, ESEM) > 0, s.crashed and depth(s) < MAXDEPTH },
      pc == "rz" implies or { now(s, DSEM) > 0, s.crashed and depth(s) > 0 },
      pc == "w1" implies now(s, FREE) > 0,
    }
  }

  pure def clear(me: Proc, pc: str): Proc =
    { ...me, pc: pc, ret: "", node: 0, g: 0, ref: 0, refv: 0, gen: 0, nxt: 0, nxtv: 0, x: 0, y: 0 }

  // fields a step no longer reads are cleared, to keep the states few
  pure def tidy(m: Proc): Proc =
    if (m.pc == "a1") { ...clear(m, "a1"), node: m.node, g: m.g }
    else if (Set("w0", "w1", "wz", "r0", "r1", "rz", "q1", "f5", "done", "dead").contains(m.pc)) clear(m, m.pc)
    else if (m.pc == "h1") { ...clear(m, "h1"), node: m.node, g: m.g, ret: m.ret, x: if (m.ret == "c") m.x else 0,
      y: if (m.ret == "c") m.y else 0 }
    else if (m.pc == "c1") clear(m, "c1")
    else if (m.pc == "f4") { ...clear(m, "f4"), ref: m.ref }
    else m

  // asleep on x: a token, or (C5) the timer, by when every write made is visible
  pure def wake(s: State, p: int, x: int, pc: str): State = {
    val me = s.procs.get(p)
    if (now(s, x) > 0) {
      val r = trytake(s, me, x)
      r.s.upd(p, clear(r.me, pc))
    } else s.upd(p, clear({ ...me, vrNew: s.clock - 1 }, pc))
  }

  pure def note(s: State): State =
    if (NK == 0) s else { ...s, was: s.was.union(Set((s.removed, s.linked))) }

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

    // ================= add_item =================
    if (pc == "w0") {
      val r = trytake(s, me, ESEM)
      r.s.upd(p, { ...r.me, pc: "w1" })
    }
    else if (pc == "w1") {   // node, value, generation, self pointer
      val n = lowest(now(s, FREE))
      val r = rmw(s, me, FREE, now(s, FREE) - bit(n))
      val g = now(s, ID)
      val i = rmw(r.s, r.me, ID, g + 1)
      val z = stores(i.s, i.me, [(vl(n), itemId(p, me.k)), (nx(n), n), (gn(n), g)])
      z.s.upd(p, { ...z.me, pc: "a1", node: n, g: g })
    }
    // ---- fifo_add ----
    else if (pc == "a1") s0.upd(p, { ...me, pc: "a2", ref: v, refv: vw })
    else if (pc == "a2") s0.upd(p, { ...me, pc: "a3", gen: v })
    else if (pc == "a3")
      s0.flt(bad(me.ref), "tail is not a node")
        .upd(p, if (v == me.ref) { ...me, pc: "a4" } else { ...me, pc: "h1", ret: "a" })
    else if (pc == "a4") s0.upd(p, { ...me, pc: "a4h", x: v + 1 })
    else if (pc == "a4h")
      s0.upd(p, if (me.x - v > MAXDEPTH) { ...nfence(me), pc: "a5" } else { ...me, pc: "a7" })
    else if (pc == "a5") s0.upd(p, { ...me, pc: if (v == me.ref) "a6" else "a1" })
    else if (pc == "a6")
      if (v == me.gen) {     // full
        val r = rmw(s0, me, FREE, now(s, FREE) + bit(me.node))
        r.s.upd(p, clear(r.me, "wz"))
      } else s0.upd(p, { ...me, pc: "a1" })
    else if (pc == "a7") {   // C1, then the linking DWCAS
      val z = stores(s, me, [(sq(me.node), me.x)])
      val r = dwcas(z.s, z.me, nx(me.ref), gn(me.ref), me.ref, me.gen, me.node, me.g)
      if (r.ok)
        { ...r.s, linked: s.linked + 1, order: s.order.append(itemId(p, me.k)) }.note()
          .flt(me.x != s.linked + 2, "sequence number is not the predecessor's + 1")
          .flt(depth(s) >= MAXDEPTH, "linked beyond the depth limit")
          .upd(p, { ...r.me, pc: "a8" })
      else r.s.upd(p, { ...r.me, pc: "a1" })
    }
    else if (pc == "a8") {
      val r = dwcas(s, me, TLO, THI, me.ref, me.gen, me.node, me.g)
      r.s.upd(p, { ...r.me, pc: "a9" })
    }
    else if (pc == "a9") {
      val r = rmw(s, me, DSEM, now(s, DSEM) + 1)
      r.s.upd(p, { ...clear(r.me, if (me.k + 1 == ITEMS) "done" else "w0"), k: me.k + 1 })
    }
    else if (pc == "wz") wake(s, p, ESEM, "w1")

    // ================= help_tail =================
    else if (pc == "h1")
      s0.upd(p, if (SAME and me.ret == "c" and v != me.y) { ...me, pc: "r1" }
                else { ...me, pc: "h2", ref: v, refv: vw })
    else if (pc == "h2") s0.upd(p, { ...me, pc: "h3", gen: v })
    else if (pc == "h3")
      if (v == me.ref) s0.upd(p, { ...nfence(me), pc: if (me.ret == "a") "a1" else "c5" })
      else if (v == 0) s0.upd(p, { ...me, pc: if (me.ret == "a") "a1" else "r1" })
      else s0.upd(p, { ...me, pc: "h4", nxt: v })
    else if (pc == "h4") s0.upd(p, { ...me, pc: "h5", y: v })
    else if (pc == "h5") {
      val r = dwcas(s, me, TLO, THI, me.ref, me.gen, me.nxt, me.y)
      r.s.upd(p, { ...r.me, pc: if (me.ret == "a") "a1" else "r1" })
    }

    // ================= remove_item =================
    else if (pc == "r0") {
      val r = trytake(s, me, DSEM)
      r.s.upd(p, { ...r.me, pc: "r1" })
    }
    // ---- fifo_remove ----
    else if (pc == "r1") s0.upd(p, { ...me, pc: "r2", gen: v })
    else if (pc == "r2") s0.upd(p, { ...fence({ ...me, ref: v, refv: vw }), pc: "r3" })
    else if (pc == "r3") s0.upd(p, { ...me, pc: if (v == me.ref) "c1" else "r4" })
    else if (pc == "r4")
      s0.flt(bad(me.ref), "head is not a node")
        .upd(p, { ...me, nxt: v, nxtv: vw, pc: if (v == 0 or v == me.ref) "r1" else "r5" })
    else if (pc == "r5") s0.upd(p, { ...fence(me), x: v, pc: "f1" })
    else if (pc == "f1") s0.upd(p, { ...me, pc: if (v == me.ref) "r1" else "f2" })
    else if (pc == "f2") s0.upd(p, { ...me, nxt: v, pc: if (v == me.ref) "r1" else "f3" })
    else if (pc == "f3") {
      val r = dwcas(s, me, HLO, HHI, me.ref, me.gen, me.nxt, me.gen + 1)
      if (r.ok)
        { ...r.s, removed: s.removed + 1,
          order: if (s.order == []) [] else s.order.tail() }.note()
          .flt(s.order == [] or s.order[0] != me.x, "not the first item")
          .upd(p, { ...r.me, pc: "f4" })
      else r.s.upd(p, { ...r.me, pc: "r1" })
    }
    else if (pc == "f4") {
      val z = stores(s, me, [(nx(me.ref), 0), (gn(me.ref), 0)])
      val r = rmw(z.s, z.me, FREE, now(s, FREE) + bit(me.ref))
      { ...r.s, reused: true }.upd(p, { ...r.me, pc: "f5" })
    }
    else if (pc == "f5") {
      val r = rmw(s, me, ESEM, now(s, ESEM) + 1)
      r.s.upd(p, clear(r.me, "r0"))
    }
    // ---- confirmed_empty ----
    else if (pc == "c1") s0.upd(p, { ...me, pc: "c2", x: v })
    else if (pc == "c2") s0.upd(p, { ...nfence({ ...me, y: v }), pc: "c3" })
    else if (pc == "c3")
      s0.upd(p, if (v != me.y) { ...me, pc: "r1" }
                else if (HELP) { ...me, pc: "h1", ret: "c" } else { ...nfence(me), pc: "c5" })
    else if (pc == "c5")
      // it must not know that a node was linked behind HEAD's
      s0.flt(v == me.x and knownNext(s, me) != me.y, "empty, but it knew of an item")
        .upd(p, if (v == me.x) clear(me, "rz") else { ...me, pc: "r1" })
    else if (pc == "rz") wake(s, p, DSEM, "r1")

    // ================= queue_depth =================
    else if (pc == "q1") s0.upd(p, { ...me, pc: "q2", x: v })
    else if (pc == "q2") s0.upd(p, { ...me, pc: "q3", gen: v })
    else if (pc == "q3") s0.upd(p, { ...me, pc: "q4", ref: v, refv: vw })
    else if (pc == "q4") s0.upd(p, { ...me, pc: "q5", y: v })
    else if (pc == "q5") {
      val y = me.y + (if (v == me.ref) 0 else 1)
      s0.upd(p, { ...nfence(me), y: y, pc: if (VALIDATE) "q6" else "q9" })
    }
    else if (pc == "q6") s0.upd(p, { ...me, pc: if (v == me.x) "q7" else "q1" })
    else if (pc == "q7") s0.upd(p, { ...me, pc: if (v == me.gen) "q8" else "q1" })
    else if (pc == "q8") s0.upd(p, { ...me, pc: if (v == me.ref) "q9" else "q1" })
    else if (pc == "q9")
      s.flt(not(s.was.contains((me.x - 1, me.y - 1))), "a count that never was")
        .upd(p, { ...clear(me, if (me.k + 1 == COUNTS) "done" else "q1"), k: me.k + 1 })
    else s
  }

  // ---- state reduction, as in queue_reuse_wm.qnt ----

  pure def over(pc: str): bool = pc == "done" or pc == "dead"

  pure def prune(s: State, x: int): List[Write] = {
    val h = s.mem.get(x)
    val f = PIDS.filter(p => not(over(s.procs.get(p).pc))).fold(s.clock, (a, p) =>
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
        val m = tidy(s.procs.get(p))
        if (over(m.pc)) { ...clear(m, m.pc), vrNew: 0, coh: LOCS.mapBy(x => 0) }
        else { ...m, vrNew: r(m.vrNew), refv: r(m.refv), nxtv: r(m.nxtv),
                     coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  var s: State

  // node 1 is the dummy, number 1; HEAD_CNT = 1
  pure def initial(x: int): int =
    if (Set(HLO, HHI, TLO, THI, nx(1), gn(1), sq(1)).contains(x)) 1
    else if (x == ID) 2
    else if (x == ESEM) MAXDEPTH
    else if (x == FREE) 2.to(NODES).fold(0, (a, n) => a + bit(n))
    else 0

  action init = s' = {
    mem: LOCS.mapBy(x => [{ ts: 1, v: initial(x) }]), clock: 2,
    procs: PIDS.mapBy(p => {
      pc: if (isP(p)) "w0" else if (isC(p)) "r0" else "q1", k: 0, ret: "", node: 0, g: 0,
      ref: 0, refv: 0, gen: 0, nxt: 0, nxtv: 0, x: 0, y: 0,
      vrNew: 1, coh: LOCS.mapBy(x => 1) }),
    linked: 0, removed: 0, order: [], was: if (NK == 0) Set() else Set((0, 0)),
    crashed: false, stale: false, reused: false, faults: Set(),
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
        s' = canon(if (k < choices(s, p) - 1) { ...n, stale: true } else n),
      }
    },
    {
      nondet p = oneOf(PIDS)
      all {
        CRASHABLE.contains(p), not(over(s.procs.get(p).pc)),
        s' = canon({ ...s, crashed: true }.upd(p, { ...s.procs.get(p), pc: "dead" })),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  /// No bad node, no wrong sequence number, no add past the limit, and every
  /// shr_q_count is the depth at some moment; each remove takes the first item.
  val noFault = s.faults == Set()

  /// When nothing moves and a consumer lives, the queue is empty.
  val noStrand = (quiescent and PIDS.exists(p => isC(p) and s.procs.get(p).pc != "dead"))
    implies depth(s) == 0

  /// When nothing moves, no live producer sleeps by a queue with room.
  val noLostRoom = quiescent implies
    PIDS.forall(p => s.procs.get(p).pc == "wz" implies depth(s) >= MAXDEPTH)

  val safety = and { noFault, noStrand, noLostRoom }

  // must be violated, or the configuration shows nothing
  val neverStale = not(s.stale)
  val neverReused = not(and { s.reused, s.linked >= NODES })
}

// ---- the protocol ----
// an adder, a remover and a counter, nodes going round
module qcw_count {
  import queue_crash_wm(NP = 1, NC = 1, NK = 1, ITEMS = 2, COUNTS = 1, NODES = 3, MAXDEPTH = 2,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
// more adds than room and than nodes: sleeps on both sides
module qcw_reuse {
  import queue_crash_wm(NP = 1, NC = 1, NK = 0, ITEMS = 4, COUNTS = 0, NODES = 3, MAXDEPTH = 1,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_2p1c {
  import queue_crash_wm(NP = 2, NC = 1, NK = 0, ITEMS = 1, COUNTS = 0, NODES = 4, MAXDEPTH = 1,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_1p2c {
  import queue_crash_wm(NP = 1, NC = 2, NK = 0, ITEMS = 2, COUNTS = 0, NODES = 4, MAXDEPTH = 2,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_writer_dies {
  import queue_crash_wm(NP = 2, NC = 1, NK = 0, ITEMS = 1, COUNTS = 0, NODES = 5, MAXDEPTH = 2,
    CRASHABLE = Set(0), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_reader_dies {
  import queue_crash_wm(NP = 1, NC = 2, NK = 0, ITEMS = 2, COUNTS = 0, NODES = 5, MAXDEPTH = 1,
    CRASHABLE = Set(1), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
// the counter while an adder may die, perhaps with TAIL behind
module qcw_count_dies {
  import queue_crash_wm(NP = 1, NC = 1, NK = 1, ITEMS = 2, COUNTS = 1, NODES = 3, MAXDEPTH = 2,
    CRASHABLE = Set(0), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }

// ---- the same, small enough to finish ----
module qcw_s_count {
  import queue_crash_wm(NP = 1, NC = 1, NK = 1, ITEMS = 1, COUNTS = 1, NODES = 3, MAXDEPTH = 1,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_s_count_dies {
  import queue_crash_wm(NP = 1, NC = 1, NK = 1, ITEMS = 1, COUNTS = 1, NODES = 3, MAXDEPTH = 1,
    CRASHABLE = Set(0), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_s_reuse {
  import queue_crash_wm(NP = 1, NC = 1, NK = 0, ITEMS = 3, COUNTS = 0, NODES = 3, MAXDEPTH = 1,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_s_writer_dies {
  import queue_crash_wm(NP = 1, NC = 1, NK = 0, ITEMS = 2, COUNTS = 0, NODES = 4, MAXDEPTH = 2,
    CRASHABLE = Set(0), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_s_reader_dies {
  import queue_crash_wm(NP = 1, NC = 2, NK = 0, ITEMS = 1, COUNTS = 0, NODES = 3, MAXDEPTH = 1,
    CRASHABLE = Set(1), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_s_1p2c {
  import queue_crash_wm(NP = 1, NC = 2, NK = 0, ITEMS = 1, COUNTS = 0, NODES = 3, MAXDEPTH = 1,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = true).* }

// ---- something removed ----
module qcw_plain_count {
  import queue_crash_wm(NP = 1, NC = 1, NK = 1, ITEMS = 2, COUNTS = 1, NODES = 3, MAXDEPTH = 2,
    CRASHABLE = Set(), KMAX = 6, ACQ = false, VALIDATE = true, HELP = true, SAME = true).* }
module qcw_no_validate {
  import queue_crash_wm(NP = 1, NC = 1, NK = 1, ITEMS = 2, COUNTS = 1, NODES = 3, MAXDEPTH = 2,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = false, HELP = true, SAME = true).* }
// 0.21.4: help_tail did not look whether TAIL still named HEAD's node
module qcw_other_node {
  import queue_crash_wm(NP = 1, NC = 1, NK = 0, ITEMS = 1, COUNTS = 0, NODES = 3, MAXDEPTH = 1,
    CRASHABLE = Set(), KMAX = 6, ACQ = true, VALIDATE = true, HELP = true, SAME = false).* }

// -*- mode: Bluespec; -*-
//
// The rules of queue_signal.qnt (N1-N3) under ARM weak memory: which add tells
// the listener that the queue is no longer empty, in src/shared_q.c.
//
// An add writes a link and then reads HEAD_CNT; a remove writes HEAD_CNT and
// then, looking for more, reads the links.  Each must see the other's write or
// be seen by it, or the listener sleeps by an item nobody told it of.  The add
// needs a full fence for that.  The remove has two safeguards, either of which
// is enough: full fences, and ALOADs, as an ordered load that reads this
// process's own DWCAS orders the loads after it behind that DWCAS (on ARM,
// atomic-ordered-before).
//
// Each load its own step:
//
//   fifo_add          linking DWCAS, DWCAS of TAIL, fence "add", HEAD_CNT
//   lifo_add          DWCAS of STACK_HEAD, fence "push"; if it was pushed on
//                     an empty stack, list_depth( q, false ): HEAD_CNT,
//                     TAIL_CNT, TAIL, last[ SEQ ], last[ next ], fence
//                     "depth", then the first three again
//   signal_arrival    sigqueue, an RMW: the kernel orders it before its receipt
//   confirmed_empty   fence "empty1", STACK_HD_CNT, STACK_HEAD, HEAD_CNT, HEAD,
//                     fence "empty2", TAIL, help_tail, fence "empty3",
//                     HEAD_CNT, STACK_HD_CNT
//
// Made weaker or simpler, so that the model allows more than the code does: a
// link, a push and a remove are one step each, at the DWCAS that succeeds, and
// what the loads before it, the semaphores and the node allocator would order
// is left out; list_depth does not compare the stack words; a remove may take
// from the item queue although the stack is not empty.
//
// Left out: nodes are not reused (queue_reuse_wm.qnt, queue_crash_wm.qnt);
// a process that dies; subscribing to SQ_EVNT_NONEMPTY again, which is a
// change of FLAGS and not of the lists.
//
// Memory is the view-based model of queue_reuse_wm.qnt (Promising-ARM style,
// no promises).
//
// Processes: 0..NP-1 add, NP is the listener, then NR others that remove.
//
module queue_signal_wm {

  const NP: int
  const NR: int
  const ITEMS: int            // per producer
  const TAKES: int            // per other remover
  const STACK: Set[int]       // producers that push on the stack
  const FENCES: Set[str]      // the full fences present
  const ALOADS: bool          // false: confirmed_empty's own loads are plain
  const KMAX: int

  type Write = { ts: int, v: int }
  type Proc = {
    pc: str, k: int, node: int, ref: int, refv: int, gen: int, x: int, y: int,
    nxt: int, vrNew: int, coh: int -> int,
  }
  type State = {
    mem: int -> List[Write], clock: int, procs: int -> Proc,
    items: int, extra: bool, stale: bool, faults: Set[str],
  }

  pure val PIDS = 0.to(NP + NR)
  pure val NODES = NP * ITEMS + 1
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val HLO = 0
  pure val HHI = 1
  pure val TLO = 2
  pure val THI = 3
  pure val SLO = 4
  pure val SHI = 5
  pure val SIG = 6            // signals sent and not yet received
  pure def nx(n: int): int = 10 * n
  pure def gn(n: int): int = 10 * n + 1
  pure def sq(n: int): int = 10 * n + 2
  pure val NOLOC = -1
  pure val LOCS: Set[int] =
    0.to(6).union(1.to(NODES).map(n => Set(nx(n), gn(n), sq(n))).flatten())

  // confirmed_empty's own loads; help_tail's (c6..c9) are always ALOADs, as the
  // link and generation it moves TAIL to must be of one write
  pure val OWN = Set("c1", "c2", "c3", "c4", "c5", "c10", "c11")

  pure def bad(n: int): bool = n < 1 or n > NODES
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
  pure def fenceIf(me: Proc, f: str): Proc = if (FENCES.contains(f)) fence(me) else me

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

  // ---- what each step loads and the view of its address ----

  pure def loadOf(me: Proc): (int, int) = {
    val pc = me.pc
    pure def at(l: int): int = if (bad(me.ref)) NOLOC else l
    if (Set("a3", "d1", "d6", "c3", "c10").contains(pc)) (HHI, 0)
    else if (pc == "c4") (HLO, 0)
    else if (Set("d3", "d8", "c5", "c6").contains(pc)) (TLO, 0)
    else if (Set("d2", "d7", "c7").contains(pc)) (THI, 0)
    else if (pc == "c1" or pc == "c11") (SHI, 0)
    else if (pc == "c2") (SLO, 0)
    else if (pc == "d4") (at(sq(me.ref)), me.refv)
    else if (pc == "d5" or pc == "c8") (at(nx(me.ref)), me.refv)
    else if (pc == "c9") (at(gn(me.ref)), me.refv)
    else (NOLOC, 0)
  }

  // what can be taken now: 0 the top of the stack, 1 the front of the queue
  pure def takeable(s: State): Set[int] =
    (if (now(s, SLO) != 0) Set(0) else Set())
      .union(if (now(s, HLO) != now(s, TLO)) Set(1) else Set())

  pure def choices(s: State, p: int): int = {
    val me = s.procs.get(p)
    val l = loadOf(me)
    if (l._1 != NOLOC) cands(s, me, l._1, l._2).length()
    else if (me.pc == "t0") 2 else 1
  }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    and { pc != "done", pc == "zz" implies now(s, SIG) > 0 }
  }

  pure def clear(me: Proc, pc: str): Proc =
    { ...me, pc: pc, node: 0, ref: 0, refv: 0, gen: 0, x: 0, y: 0, nxt: 0 }

  pure def nextAdd(me: Proc): Proc =
    { ...clear(me, if (me.k + 1 == ITEMS) "done" else "a0"), k: me.k + 1 }

  // signal_arrival, or not
  pure def tell(s: State, p: int, me: Proc, ahead: int): State =
    if (ahead <= 0) s.upd(p, { ...clear(me, "s0"), k: me.k }) else s.upd(p, nextAdd(me))

  // one step of remove_front or remove_top, at its DWCAS
  pure def takeOne(s: State, me: Proc, c: int): { s: State, me: Proc } = {
    val lo = if (c == 0) SLO else HLO
    val hi = if (c == 0) SHI else HHI
    val n = now(s, lo)
    val g = now(s, hi)
    val r = dwcas(s, me, lo, hi, n, g, now(s, nx(n)), g + 1)
    val z = stores(r.s, r.me, [(nx(n), 0), (gn(n), 0)])
    { s: { ...z.s, items: s.items - 1 }, me: z.me }
  }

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
                                   vrNew: if (ALOADS or not(OWN.contains(pc))) vw else me0.vrNew } else me0
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    if (pc == "a0") {
      val n = 2 + p * ITEMS + me.k
      if (STACK.contains(p)) {          // ---- lifo_add ----
        val top = now(s, SLO)
        val cnt = now(s, SHI)
        val below = if (top == 0) 0 else now(s, sq(top))
        val z = stores(s, me, [(nx(n), top), (gn(n), cnt), (sq(n), below + 1)])
        val r = dwcas(z.s, z.me, SLO, SHI, top, cnt, n, cnt + 1)
        val m = fenceIf(r.me, "push")
        val t = { ...r.s, items: s.items + 1 }
        if (below > 0) t.upd(p, nextAdd(m)) else t.upd(p, { ...clear(m, "d1"), k: me.k })
      } else {                          // ---- fifo_add ----
        val last = now(s, TLO)
        val g = now(s, THI)
        if (now(s, nx(last)) != last) { // help_tail
          val h = dwcas(s, me, TLO, THI, last, g, now(s, nx(last)), now(s, gn(last)))
          h.s.upd(p, h.me)
        } else {
          val seq = now(s, sq(last)) + 1
          val z = stores(s, me, [(nx(n), n), (gn(n), n), (sq(n), seq)])
          val r = dwcas(z.s, z.me, nx(last), gn(last), last, g, n, n)
          { ...r.s, items: s.items + 1 }
            .flt(not(r.ok), "the link failed")
            .upd(p, { ...r.me, pc: "a2", node: n, ref: last, gen: g, x: seq })
        }
      }
    }
    else if (pc == "a2") {
      val r = dwcas(s, me, TLO, THI, me.ref, me.gen, me.node, me.node)
      r.s.upd(p, { ...clear(fenceIf(r.me, "add"), "a3"), x: me.x })
    }
    else if (pc == "a3") s0.tell(p, me, me.x - v - 1)      // N1
    else if (pc == "s0") {
      val r = rmw(s, me, SIG, now(s, SIG) + 1)
      r.s.upd(p, nextAdd(r.me))
    }

    // ---- list_depth( q, false ), N2 ----
    else if (pc == "d1") s0.upd(p, { ...me, pc: "d2", x: v })
    else if (pc == "d2") s0.upd(p, { ...me, pc: "d3", gen: v })
    else if (pc == "d3") s0.upd(p, { ...me, pc: "d4", ref: v, refv: vw })
    else if (pc == "d4") s0.upd(p, { ...me, pc: "d5", y: v - me.x })
    else if (pc == "d5")
      s0.upd(p, { ...fenceIf(me, "depth"), pc: "d6", y: me.y + (if (v == me.ref) 0 else 1) })
    else if (pc == "d6") s0.upd(p, if (v == me.x) { ...me, pc: "d7" } else clear(me, "d1"))
    else if (pc == "d7") s0.upd(p, if (v == me.gen) { ...me, pc: "d8" } else clear(me, "d1"))
    else if (pc == "d8") if (v == me.ref) s0.tell(p, me, me.y) else s0.upd(p, clear(me, "d1"))

    // ---- the listener: confirmed_empty, then a remove or sleep ----
    else if (pc == "c0") s.upd(p, clear(fenceIf(me, "empty1"), "c1"))
    else if (pc == "c1") s0.upd(p, { ...me, pc: "c2", y: v })
    else if (pc == "c2") s0.upd(p, if (v != 0) clear(me, "t0") else { ...me, pc: "c3" })
    else if (pc == "c3") s0.upd(p, { ...me, pc: "c4", x: v })
    else if (pc == "c4") s0.upd(p, { ...fenceIf(me, "empty2"), pc: "c5", nxt: v })
    else if (pc == "c5")
      s0.upd(p, if (v != me.nxt) clear(me, "t0") else { ...me, pc: "c6", nxt: 0 })
    else if (pc == "c6") s0.upd(p, { ...me, pc: "c7", ref: v, refv: vw })
    else if (pc == "c7") s0.upd(p, { ...me, pc: "c8", gen: v })
    else if (pc == "c8")
      if (v == me.ref)
        s0.upd(p, { ...clear(fenceIf(me, "empty3"), "c10"), x: me.x, y: me.y })
      else if (v == 0) s0.upd(p, clear(me, "t0"))
      else s0.upd(p, { ...me, pc: "c9", nxt: v })
    else if (pc == "c9") {
      val r = dwcas(s0, me, TLO, THI, me.ref, me.gen, me.nxt, v)
      r.s.upd(p, clear(r.me, "t0"))
    }
    else if (pc == "c10")
      s0.upd(p, if (v == me.x) { ...clear(me, "c11"), y: me.y } else clear(me, "t0"))
    else if (pc == "c11") s0.upd(p, clear(me, if (v == me.y) "zz" else "t0"))
    else if (pc == "zz") {              // a signal comes
      val r = rmw(s, me, SIG, now(s, SIG) - 1)
      { ...r.s, extra: s.extra or s.items == 0 }.upd(p, clear(r.me, "c0"))
    }

    // ---- a remove, by the listener or another ----
    else if (pc == "t0") {
      val again = if (p == NP) "c0" else if (me.k + 1 == TAKES) "done" else "t0"
      if (takeable(s).contains(k)) {
        val r = takeOne(s, me, k)
        r.s.upd(p, { ...clear(r.me, again), k: if (p == NP) 0 else me.k + 1 })
      } else if (p == NP) s.upd(p, clear(me, "c0")) else s
    }
    else s
  }

  // ---- state reduction, as in queue_reuse_wm.qnt ----

  pure def over(pc: str): bool = pc == "done"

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
        val m = s.procs.get(p)
        if (over(m.pc)) { ...clear(m, m.pc), vrNew: 0, coh: LOCS.mapBy(x => 0) }
        else { ...m, vrNew: r(m.vrNew), refv: r(m.refv),
                     coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  var s: State

  // node 1 is the dummy, number 1; HEAD_CNT = 1
  pure def initial(x: int): int =
    if (Set(HLO, HHI, TLO, THI, nx(1), gn(1), sq(1)).contains(x)) 1 else 0

  action init = s' = {
    mem: LOCS.mapBy(x => [{ ts: 1, v: initial(x) }]), clock: 2,
    procs: PIDS.mapBy(p => {
      pc: if (p < NP) "a0" else if (p == NP) "c0" else "t0", k: 0, node: 0,
      ref: 0, refv: 0, gen: 0, x: 0, y: 0, nxt: 0, vrNew: 1, coh: LOCS.mapBy(x => 1) }),
    items: 0, extra: false, stale: false, faults: Set(),
  }

  // another remover that finds nothing just looks again: it is at rest
  val quiescent = PIDS.forall(p => or {
    not(canStep(s, p)), and { p > NP, takeable(s) == Set() } })

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet k = oneOf(0.to(KMAX))
      all {
        canStep(s, p),
        k < choices(s, p),
        val n = advance(s, p, k)
        s' = canon(if (loadOf(s.procs.get(p))._1 != NOLOC and k < choices(s, p) - 1)
                     { ...n, stale: true } else n),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  val noFault = s.faults == Set()

  /// At rest, the listener is not asleep with an item on the queue.
  val noSleeper = quiescent implies s.items == 0

  val safety = and { noFault, noSleeper }

  // must be violated, or the configuration shows nothing
  val neverStale = not(s.stale)
  val neverExtra = not(s.extra)
}

// ---- as in the code ----
module sigw_1p {
  import queue_signal_wm(NP = 1, NR = 0, ITEMS = 3, TAKES = 0, STACK = Set(),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
// two adds at once
module sigw_2p {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
module sigw_push {
  import queue_signal_wm(NP = 1, NR = 0, ITEMS = 2, TAKES = 0, STACK = Set(0),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
// one adds to the item queue, one pushes on the stack
module sigw_mixed {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(1),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
module sigw_2push {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(0, 1),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
// the last item is taken by another process, not the listener
module sigw_other {
  import queue_signal_wm(NP = 1, NR = 1, ITEMS = 2, TAKES = 1, STACK = Set(),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
module sigw_other_mixed {
  import queue_signal_wm(NP = 2, NR = 1, ITEMS = 1, TAKES = 1, STACK = Set(1),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }

// ---- something left out ----
// fails
module sigw_no_add {
  import queue_signal_wm(NP = 1, NR = 0, ITEMS = 2, TAKES = 0, STACK = Set(),
    FENCES = Set("push", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
// neither fence of a push: fails
module sigw_no_push_depth {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(1),
    FENCES = Set("add", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
// a push without its own fence; list_depth has one before its second reads
module sigw_no_push {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(1),
    FENCES = Set("add", "depth", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
// list_depth without the fence before its second reads
module sigw_no_depth {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(1),
    FENCES = Set("add", "push", "empty1", "empty2", "empty3"), ALOADS = true, KMAX = 6).* }
// the listener without its fences
module sigw_no_empty {
  import queue_signal_wm(NP = 1, NR = 0, ITEMS = 2, TAKES = 0, STACK = Set(),
    FENCES = Set("add", "push", "depth"), ALOADS = true, KMAX = 6).* }
// the same, with the stack
module sigw_no_empty_mixed {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(1),
    FENCES = Set("add", "push", "depth"), ALOADS = true, KMAX = 6).* }
// the listener with its fences and plain loads
module sigw_plain {
  import queue_signal_wm(NP = 1, NR = 0, ITEMS = 2, TAKES = 0, STACK = Set(),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = false, KMAX = 6).* }
// the same, with the stack
module sigw_plain_mixed {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(1),
    FENCES = Set("add", "push", "depth", "empty1", "empty2", "empty3"), ALOADS = false, KMAX = 6).* }
// neither: fails
module sigw_plain_no_empty {
  import queue_signal_wm(NP = 1, NR = 0, ITEMS = 2, TAKES = 0, STACK = Set(),
    FENCES = Set("add", "push", "depth"), ALOADS = false, KMAX = 6).* }
// plain loads, without the fence before the first: fails
module sigw_plain_no_empty1 {
  import queue_signal_wm(NP = 2, NR = 0, ITEMS = 1, TAKES = 0, STACK = Set(1),
    FENCES = Set("add", "push", "depth", "empty2", "empty3"), ALOADS = false, KMAX = 6).* }

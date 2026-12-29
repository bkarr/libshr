// -*- mode: Bluespec; -*-
//
// shr_q_head (src/shared_q.c) saying that the queue is empty, under ARM weak
// memory, while others move items between the item queue and the adaptive
// LIFO stack.
//
// An item is on the item queue or on the stack. shr_q_head looks at the first
// item of the queue and, if there is none, at the top of the stack. Each look
// is right for its own list, but they are made one after the other: an item
// may be added to the queue after the first look, and then the last one leave
// the stack before the second. Both looks find nothing, and there was never
// nothing (0.21.5).
//
// So two empty looks are not believed: confirmed_empty(), which a remove uses,
// reads STACK_HD_CNT and an empty STACK_HEAD, finds the item queue empty
// (list_is_empty, C3), and then finds STACK_HD_CNT unchanged. The stack was
// empty all that time, and the item queue at a moment in it.
//
// Here the workers never take the last item, so every "empty" is wrong. What
// is returned for an item found is not looked at (queue_head_wm.qnt); finding
// one ends the call.
//
// Shared state, one location each: HEAD (HLO), HEAD_CNT (HHI), TAIL (TLO), TAIL_CNT
// (THI), STACK_HEAD (SLO), STACK_HD_CNT (SHI), nx(n) and gn(n) the two words of
// node n, and FREE the set of free nodes as a bitmask, taken and given back
// with a read-modify-write. A node is reused at once, and its next is 0 while
// it is free. The link of an add and the move of TAIL are two steps, and
// shr_q_head helps with the second. Other calls are one step each, on the
// latest values, as their DWCAS sees them.
//
// Memory is the view-based model of queue_signal_wm.qnt (Promising-ARM
// style, no promises).
//
// Variants:
//   CONFIRM   two empty looks are confirmed (false: 0.21.5)
//   RECHECK   confirmed_empty reads STACK_HD_CNT again at the end
//
module queue_head_empty_wm {

  const WORKERS: int
  const OPS: int            // calls each worker makes
  const ONSTACK: bool       // the first item is on the stack (false: the queue)
  const ITEMS: int          // items at the start, 0 or 1
  const NODES: int
  const KMAX: int
  const CONFIRM: bool
  const RECHECK: bool

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str, k: int,
    node: int, ref: int, refv: int, gen: int, nxt: int,
    x: int, h: int, y: int,       // HEAD_CNT, HEAD and STACK_HD_CNT as read
    again: bool,                  // in confirmed_empty
    vrNew: int, coh: int -> int,
  }

  type State = {
    mem: int -> List[Write], clock: int, procs: int -> Proc,
    items: int, uid: int,         // ghost: items, a number for each link
    said: str,                    // ghost: what shr_q_head returned
    stale: bool, faults: Set[str],
  }

  pure val PIDS = 0.to(WORKERS)
  pure val LOOK = WORKERS
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val HLO = 1
  pure val HHI = 2
  pure val TLO = 3
  pure val THI = 4
  pure val SLO = 5
  pure val SHI = 6
  pure val FREE = 7
  pure def nx(n: int): int = 10 + n
  pure def gn(n: int): int = 20 + n
  pure val NOLOC = -1
  pure val LOCS: Set[int] = 1.to(7).union(1.to(NODES).map(n => Set(nx(n), gn(n))).flatten())

  pure def bit(n: int): int = 2^n
  pure def has(mask: int, n: int): bool = (mask / bit(n)) % 2 == 1
  pure def lowest(mask: int): int = 1.to(NODES).fold(0, (a, n) =>
    if (has(mask, n) and (a == 0 or n < a)) n else a)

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
    if (pc == "l1" or pc == "l8") (HHI, 0)
    else if (pc == "l2") (HLO, 0)
    else if (pc == "l3" or pc == "l4") (TLO, 0)
    else if (pc == "l5") (THI, 0)
    else if (pc == "l6") (at(nx(me.ref)), me.refv)
    else if (pc == "l7") (at(gn(me.ref)), me.refv)
    else if (Set("s1", "c1", "c3").contains(pc)) (SHI, 0)
    else if (pc == "s2" or pc == "c2") (SLO, 0)
    else (NOLOC, 0)
  }

  // the calls a worker can make: 0 an add to the queue, 1 a push on the
  // stack, 2 a remove from the queue, 3 one from the stack
  pure def able(s: State): Set[int] =
    (if (now(s, FREE) != 0) Set(0, 1) else Set())
      .union(if (s.items > 1 and now(s, HLO) != now(s, TLO)) Set(2) else Set())
      .union(if (s.items > 1 and now(s, SLO) != 0) Set(3) else Set())

  pure def choices(s: State, p: int): int = {
    val me = s.procs.get(p)
    val l = loadOf(me)
    if (l._1 != NOLOC) cands(s, me, l._1, l._2).length()
    else if (me.pc == "w0") 4 else 1
  }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    pc != "done" and (pc == "w0" implies able(s) != Set())
  }

  pure def clear(me: Proc, pc: str): Proc =
    { ...me, pc: pc, node: 0, ref: 0, refv: 0, gen: 0, nxt: 0, x: 0, h: 0, y: 0, again: false }
  pure def nextOp(me: Proc): Proc =
    { ...clear(me, if (me.k + 1 == OPS) "done" else "w0"), k: me.k + 1 }

  pure def takeNode(s: State, me: Proc): { s: State, me: Proc, n: int } = {
    val m = now(s, FREE)
    val n = lowest(m)
    val r = rmw(s, me, FREE, m - bit(n))
    { s: r.s, me: r.me, n: n }
  }

  // remove_front or remove_top, and the node given back
  pure def takeOne(s: State, me: Proc, lo: int, hi: int): { s: State, me: Proc } = {
    val n = now(s, lo)
    val g = now(s, hi)
    val r = dwcas(s, me, lo, hi, n, g, now(s, nx(n)), g + 1)
    val z = stores(r.s, r.me, [(nx(n), 0), (gn(n), 0)])
    val f = rmw(z.s, z.me, FREE, now(z.s, FREE) + bit(n))
    { s: { ...f.s, items: s.items - 1 }, me: f.me }
  }

  pure def finish(s: State, p: int, me: Proc, what: str): State =
    { ...s, said: what }.upd(p, clear(me, "done"))

  // both looks have found nothing
  pure def bothEmpty(s: State, p: int, me: Proc): State =
    if (CONFIRM) s.upd(p, { ...clear(fence(me), "c1"), again: true })
    else finish(s, p, me, "empty")

  // the item queue is empty (HEAD_CNT unchanged, C3)
  pure def listEmpty(s: State, p: int, me: Proc): State =
    if (not(me.again)) s.upd(p, clear(me, "s1"))
    else if (RECHECK) s.upd(p, { ...clear(me, "c3"), y: me.y, again: true })
    else finish(s, p, me, "empty")

  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val ld = loadOf(me0)
    val isLoad = ld._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, ld._1, ld._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    val vw = max2(max2(ld._2, me0.vrNew), w.ts)
    val me = if (isLoad) { ...me0, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)), vrNew: vw }
             else me0
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    // ---- the workers ----
    if (pc == "w0") {
      if (not(able(s).contains(k))) s
      else if (k == 0) {                // fifo_add, up to its link
        val last = now(s, TLO)
        val g = now(s, THI)
        if (now(s, nx(last)) != last) { // help_tail
          val t = dwcas(s, me, TLO, THI, last, g, now(s, nx(last)), now(s, gn(last)))
          t.s.upd(p, t.me)
        } else {
          val a = takeNode(s, me)
          val u = s.uid + 1
          val z = stores(a.s, a.me, [(nx(a.n), a.n), (gn(a.n), u)])
          val r = dwcas(z.s, z.me, nx(last), gn(last), last, now(s, gn(last)), a.n, u)
          { ...r.s, items: s.items + 1, uid: u }
            .flt(not(r.ok), "the link failed")
            .upd(p, { ...r.me, pc: "w1", node: a.n, ref: last, gen: g, nxt: u })
        }
      }
      else if (k == 1) {                // lifo_add
        val a = takeNode(s, me)
        val top = now(s, SLO)
        val c = now(s, SHI)
        val z = stores(a.s, a.me, [(nx(a.n), top), (gn(a.n), c)])
        val r = dwcas(z.s, z.me, SLO, SHI, top, c, a.n, c + 1)
        { ...r.s, items: s.items + 1 }.upd(p, nextOp(r.me))
      }
      else {
        val r = if (k == 2) takeOne(s, me, HLO, HHI) else takeOne(s, me, SLO, SHI)
        r.s.upd(p, nextOp(r.me))
      }
    }
    else if (pc == "w1") {              // fifo_add moves TAIL
      val r = dwcas(s, me, TLO, THI, me.ref, me.gen, me.node, me.nxt)
      r.s.upd(p, nextOp(r.me))
    }

    // ---- shr_q_head: read_first_item( HEAD ), list_is_empty, help_tail ----
    else if (pc == "l1") s0.upd(p, { ...me, pc: "l2", x: v })
    else if (pc == "l2")
      s0.upd(p, { ...fence(me), pc: if (me.again) "l4" else "l3", h: v })
    else if (pc == "l3")
      if (v == me.h) s0.upd(p, { ...me, pc: "l4" }) else finish(s0, p, me, "item")
    else if (pc == "l4") s0.upd(p, { ...me, pc: "l5", ref: v, refv: vw })
    else if (pc == "l5") s0.upd(p, { ...me, pc: "l6", gen: v })
    else if (pc == "l6")
      if (v == me.ref)
        s0.upd(p, if (me.ref == me.h) { ...fence(me), pc: "l8" } else clear(me, "l1"))
      else if (v == 0) s0.upd(p, clear(me, "l1"))
      else s0.upd(p, { ...me, pc: "l7", nxt: v })
    else if (pc == "l7") {
      val r = dwcas(s0, me, TLO, THI, me.ref, me.gen, me.nxt, v)
      r.s.upd(p, clear(r.me, "l1"))
    }
    else if (pc == "l8") if (v == me.x) listEmpty(s0, p, me) else s0.upd(p, clear(me, "l1"))

    // ---- read_first_item( STACK_HEAD ) ----
    else if (pc == "s1") s0.upd(p, { ...me, pc: "s2", y: v })
    else if (pc == "s2") if (v == 0) bothEmpty(s0, p, fence(me)) else finish(s0, p, me, "item")

    // ---- confirmed_empty, with l1..l8 in the middle ----
    else if (pc == "c1") s0.upd(p, { ...me, pc: "c2", y: v })
    else if (pc == "c2") s0.upd(p, if (v == 0) { ...me, pc: "l1" } else clear(me, "l1"))
    else if (pc == "c3") if (v == me.y) finish(s0, p, me, "empty") else s0.upd(p, clear(me, "l1"))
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

  // node 1 is the dummy; the first item, if any, is in node 2
  pure val LISTED = ITEMS == 1 and not(ONSTACK)
  pure val PUSHED = ITEMS == 1 and ONSTACK
  pure def initial(x: int): int =
    if (Set(HLO, HHI, nx(1), gn(1)).contains(x)) (if (LISTED and (x == nx(1) or x == gn(1))) 2 else 1)
    else if (x == TLO or x == THI) (if (LISTED) 2 else 1)
    else if (x == SLO) (if (PUSHED) 2 else 0)
    else if (LISTED and (x == nx(2) or x == gn(2))) 2
    else if (x == FREE) (2 + ITEMS).to(NODES).fold(0, (a, n) => a + bit(n))
    else 0

  action init = s' = {
    mem: LOCS.mapBy(x => [{ ts: 1, v: initial(x) }]), clock: 2,
    procs: PIDS.mapBy(p => {
      pc: if (p == LOOK) "l1" else if (OPS == 0) "done" else "w0", k: 0,
      node: 0, ref: 0, refv: 0, gen: 0, nxt: 0, x: 0, h: 0, y: 0, again: false,
      vrNew: 1, coh: LOCS.mapBy(x => 1) }),
    items: ITEMS, uid: 2, said: "", stale: false, faults: Set(),
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet k = oneOf(0.to(max2(KMAX, 3)))
      all {
        canStep(s, p), k < choices(s, p),
        s' = canon({ ...advance(s, p, k),
                     stale: s.stale or (loadOf(s.procs.get(p))._1 != NOLOC and k < choices(s, p) - 1) }),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  val noFalseEmpty = ITEMS > 0 implies s.said != "empty"
  val safety = and { s.faults == Set(), s.items >= ITEMS, noFalseEmpty }

  // witnesses, expected to be VIOLATED
  val neverEmpty = s.said != "empty"
  val neverItem = s.said != "item"
  val neverStale = not(s.stale)
  val neverConfirms = s.procs.get(LOOK).pc != "c3"
  val neverHelps = s.procs.get(LOOK).pc != "l7"
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// one other process, that makes six calls; the item starts on the stack
module qhe_stack {
  import queue_head_empty_wm(WORKERS = 1, OPS = 6, ONSTACK = true, ITEMS = 1, NODES = 4,
                             KMAX = 8, CONFIRM = true, RECHECK = true).*
}

// the item starts on the item queue
module qhe_queue {
  import queue_head_empty_wm(WORKERS = 1, OPS = 6, ONSTACK = false, ITEMS = 1, NODES = 4,
                             KMAX = 8, CONFIRM = true, RECHECK = true).*
}

// two others, two calls each
module qhe_two {
  import queue_head_empty_wm(WORKERS = 2, OPS = 2, ONSTACK = true, ITEMS = 1, NODES = 4,
                             KMAX = 8, CONFIRM = true, RECHECK = true).*
}

// an empty queue is said to be empty (neverEmpty is violated)
module qhe_nothing {
  import queue_head_empty_wm(WORKERS = 1, OPS = 0, ONSTACK = false, ITEMS = 0, NODES = 2,
                             KMAX = 8, CONFIRM = true, RECHECK = true).*
}

// ---- variants, expected to FAIL ----

// 0.21.5: the queue, then the stack, and that is believed
module qhe_two_looks {
  import queue_head_empty_wm(WORKERS = 1, OPS = 4, ONSTACK = true, ITEMS = 1, NODES = 4,
                             KMAX = 8, CONFIRM = false, RECHECK = true).*
}

// STACK_HD_CNT is not read again
module qhe_no_recheck {
  import queue_head_empty_wm(WORKERS = 1, OPS = 4, ONSTACK = true, ITEMS = 1, NODES = 4,
                             KMAX = 8, CONFIRM = true, RECHECK = false).*
}

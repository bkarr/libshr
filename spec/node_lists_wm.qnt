// -*- mode: Bluespec; -*-
//
// The linked lists of nodes under ARM weak memory: what a list's tail may
// name while nodes are linked, helped, removed and used again.
//
// queue_reuse_wm.qnt has these steps too, but gives a node its slot and its
// number in one step, numbers from 1, and says nothing of the tail.  Two
// faults in the C hid behind that (Switches, below).
//
// Kept (src/shared_int.c):
//
//   add_end             gen from ID_CNTR; node[ 0 ] = slot and node[ 1 ] =
//                       gen, each a step of its own and in either order (they
//                       are plain stores); tail read; at the end, DWCAS the
//                       last node and then the tail, else read what follows
//                       the tail and DWCAS the tail on
//   realloc_pooled_mem  gen, head and tail read, remove_front, memset of
//                       the node, a word at a time
//   remove_front        ORDER_READS(), tail check, next, DWCAS
//
// Two lists: "F", the spare nodes, and "Q", any other list (items, events).
// A process runs a script of
//
//   ("free", n)    add_end( n, FREE_TAIL ), for a node n of its own
//   ("add", n)     add_end( n, TAIL )
//   ("reuse", 0)   realloc_pooled_mem on F, and add_end( node, TAIL ) if
//                  it got one
//
// The memory is that of queue_reuse_wm.qnt: a plain load may return an old
// value, a DWCAS is acquire + release, ORDER_READS() raises vrNew.
//
// Switches:
//   FIRST     the first number that ID_CNTR gives, to the first spare node.
//             0 is also what a cleared node holds
//   HELP_OR   the load of the slot after the tail is ordered before that of
//             its number (ALOAD), so the pair is of one moment or fails
//
module node_lists_wm {

  const NP: int
  const SCRIPT: int -> List[(str, int)]
  const NN: int            // nodes: 1 is F's first, 2 is Q's, the rest belong
                           // to the scripts
  const KMAX: int
  const FIRST: int
  const HELP_OR: bool

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    at: int,                 // place in the script
    node: int, gen: int,     // node being added, and its number
    ref: int, refv: int,     // head as read, and the view
    cnt: int, nxt: int,
    tl: int, tlv: int, th: int, al: int, ah: int,
    lst: str,
    vrNew: int,
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    procs: int -> Proc,
    added: Set[(str, int)],  // (list, node) of each add_end that returned
    reused: Set[int],        // nodes taken from F
    faults: Set[str],
  }

  pure val PIDS = 0.to(NP - 1)
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  // locations
  pure val ID = 0
  pure val HLO = 2
  pure val HHI = 3
  pure val TLO = 4
  pure val THI = 5
  pure val FHL = 6
  pure val FHH = 7
  pure val FTL = 8
  pure val FTH = 9
  pure def nx(n: int): int = 100 + 10 * n
  pure def gn(n: int): int = 101 + 10 * n
  pure val NOLOC = -1
  pure val LOCS: Set[int] =
    0.to(9).union(1.to(NN).map(n => Set(nx(n), gn(n))).flatten())

  pure def headOf(l: str): int = if (l == "Q") HLO else FHL
  pure def hcntOf(l: str): int = if (l == "Q") HHI else FHH
  pure def tailOf(l: str): int = if (l == "Q") TLO else FTL
  pure def tcntOf(l: str): int = if (l == "Q") THI else FTH

  pure def bad(n: int): bool = n < 1 or n > NN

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

  // stores, in the order given
  pure def stores(s: State, me: Proc, ws: List[(int, int)]): { s: State, me: Proc } =
    ws.foldl({ s: s, me: me }, (a, w) =>
      { s: { ...a.s, mem: a.s.mem.set(w._1, a.s.mem.get(w._1).append({ ts: a.s.clock, v: w._2 })),
             clock: a.s.clock + 1 },
        me: { ...a.me, coh: a.me.coh.set(w._1, a.s.clock) } })

  pure def rmw(s: State, me: Proc, x: int, nv: int): { s: State, me: Proc } = {
    val a = latest(s, x)
    stores(s, { ...me, vrNew: max2(me.vrNew, a.ts) }, [(x, nv)])
  }

  pure def dwcas(s: State, me: Proc, lo: int, hi: int, eLo: int, eHi: int, nLo: int, nHi: int)
      : { ok: bool, s: State, me: Proc } = {
    val a = latest(s, lo)
    val b = latest(s, hi)
    val me1 = { ...me, vrNew: max2(me.vrNew, max2(a.ts, b.ts)),
                coh: me.coh.set(lo, max2(me.coh.get(lo), a.ts)).set(hi, max2(me.coh.get(hi), b.ts)) }
    if (a.v == eLo and b.v == eHi) {
      // both words written by one instruction: one timestamp
      val t = s.clock
      { ok: true,
        s: { ...s, clock: t + 1,
             mem: s.mem.set(lo, s.mem.get(lo).append({ ts: t, v: nLo }))
                       .set(hi, s.mem.get(hi).append({ ts: t, v: nHi })) },
        me: { ...me1, coh: me1.coh.set(lo, t).set(hi, t) } }
    } else { ok: false, s: s, me: me1 }
  }

  // ---- what each step loads ----

  pure def loadOf(s: State, p: int): (int, int) = {
    val me = s.procs.get(p)
    val pc = me.pc
    val L = me.lst
    // realloc_pooled_mem
    if (pc == "R1") (FHH, 0)
    else if (pc == "R2") (FHL, 0)
    else if (pc == "R3") (FTL, 0)
    // remove_front
    else if (pc == "RF1") (FTL, 0)
    else if (pc == "RF2") (if (bad(me.ref)) NOLOC else nx(me.ref), me.refv)
    // add_end
    else if (pc == "A4") (tailOf(L), 0)
    else if (pc == "A4h") (tcntOf(L), 0)
    else if (pc == "A5" or pc == "A7") (if (bad(me.tl)) NOLOC else nx(me.tl), me.tlv)
    else if (pc == "A7h") (if (bad(me.tl)) NOLOC else gn(me.tl), me.tlv)
    else (NOLOC, 0)
  }

  // a load has a choice of values, and naming a node one of the order
  pure def choices(s: State, p: int): int = {
    val l = loadOf(s, p)
    if (l._1 != NOLOC) cands(s, s.procs.get(p), l._1, l._2).length()
    else if (s.procs.get(p).pc == "A2") 2 else 1
  }

  pure def canStep(s: State, p: int): bool = s.procs.get(p).pc != "done"

  // registers are cleared once they are dead, or states that differ only in
  // them would be explored apart
  pure def retake(me: Proc): Proc = { ...me, pc: "R1", ref: 0, refv: 0, cnt: 0, nxt: 0 }
  pure def readd(me: Proc): Proc = { ...me, pc: "A4", tl: 0, tlv: 0, th: 0, al: 0, ah: 0 }

  pure def clear(me: Proc, pc: str): Proc =
    { ...me, pc: pc, node: 0, gen: 0, ref: 0, refv: 0, cnt: 0, nxt: 0,
      tl: 0, tlv: 0, th: 0, al: 0, ah: 0 }

  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val ld = loadOf(s, p)
    val isLoad = ld._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, ld._1, ld._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    val vw = max2(max2(ld._2, me0.vrNew), w.ts)
    val me = if (isLoad) { ...me0, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)) } else me0
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")
    val L = me.lst

    if (pc == "next") {
      val sc = SCRIPT.get(p)
      if (me.at >= sc.length()) s.upd(p, clear(me, "done"))
      else {
        val op = sc[me.at]
        s.upd(p, { ...clear(me, if (op._1 == "reuse") "R1" else "A1"),
                   at: me.at + 1, node: op._2, lst: if (op._1 == "free") "F" else "Q" })
      }
    }

    // ---- realloc_pooled_mem( FREE_HEAD, FREE_HD_CNT, FREE_TAIL ) ----
    else if (pc == "R1") s0.upd(p, { ...me, pc: "R2", cnt: v })
    else if (pc == "R2") s0.upd(p, { ...me, pc: "R3", ref: v, refv: vw })
    else if (pc == "R3")
      if (me.ref == v) s0.upd(p, clear(me, "next"))        // none to be had
      else s0.upd(p, { ...me, pc: "RF0" })
    // ---- remove_front ----
    else if (pc == "RF0") s.upd(p, { ...fence(me), pc: "RF1" })
    else if (pc == "RF1")
      s0.upd(p, if (bad(me.ref) or me.ref == v) retake(me) else { ...me, pc: "RF2" })
    else if (pc == "RF2")
      s0.upd(p, if (v == me.ref) retake(me) else { ...me, pc: "RF3", nxt: v, refv: 0 })
    else if (pc == "RF3") {
      val r = dwcas(s, me, FHL, FHH, me.ref, me.cnt, me.nxt, me.cnt + 1)
      if (r.ok) { ...r.s, reused: r.s.reused.union(Set(me.ref)) }
                  .upd(p, { ...retake(r.me), pc: "Z1", node: me.ref })
      else r.s.upd(p, retake(r.me))
    }
    // ---- memset ----
    else if (pc == "Z1") {
      val z = stores(s, me, [(nx(me.node), 0)])
      z.s.upd(p, { ...z.me, pc: "Z2" })
    }
    else if (pc == "Z2") {
      val z = stores(s, me, [(gn(me.node), 0)])
      z.s.upd(p, { ...z.me, pc: "A1", lst: "Q" })
    }

    // ---- add_end( node, tail ) ----
    else if (pc == "A1") {
      val g = now(s, ID)
      val r = rmw(s, me, ID, g + 1)
      r.s.upd(p, { ...r.me, pc: "A2", gen: g })
    }
    else if (pc == "A2") {
      val z = stores(s, me, [if (k == 0) (nx(me.node), me.node) else (gn(me.node), me.gen)])
      z.s.upd(p, { ...z.me, pc: if (k == 0) "A3g" else "A3n" })
    }
    else if (pc == "A3g") {
      val z = stores(s, me, [(gn(me.node), me.gen)])
      z.s.upd(p, { ...z.me, pc: "A4" })
    }
    else if (pc == "A3n") {
      val z = stores(s, me, [(nx(me.node), me.node)])
      z.s.upd(p, { ...z.me, pc: "A4" })
    }
    else if (pc == "A4") s0.upd(p, { ...me, pc: "A4h", tl: v, tlv: vw })
    else if (pc == "A4h") s0.upd(p, { ...me, pc: "A5", th: v })
    else if (pc == "A5")
      s0.flt(bad(me.tl), "add_end: tail is not a node")
        .upd(p, if (bad(me.tl)) readd(me)
                else if (me.tl == v) { ...me, pc: "A6", tlv: 0 } else { ...me, pc: "A7" })
    else if (pc == "A6") {
      val r = dwcas(s, me, nx(me.tl), gn(me.tl), me.tl, me.th, me.node, me.gen)
      r.s.upd(p, if (r.ok) { ...r.me, pc: "A6b" } else readd(r.me))
    }
    else if (pc == "A6b") {
      val r = dwcas(s, me, tailOf(L), tcntOf(L), me.tl, me.th, me.node, me.gen)
      { ...r.s, added: r.s.added.union(Set((L, me.node))) }.upd(p, clear(r.me, "next"))
    }
    else if (pc == "A7") {
      val m = { ...me, pc: "A7h", al: v }
      s0.upd(p, if (HELP_OR) { ...m, vrNew: max2(m.vrNew, vw) } else m)
    }
    else if (pc == "A7h") s0.upd(p, { ...me, pc: "A8", ah: v })
    else if (pc == "A8") {
      val r = dwcas(s, me, tailOf(L), tcntOf(L), me.tl, me.th, me.al, me.ah)
      r.s.upd(p, readd(r.me))
    }
    else s
  }

  // ---- state reduction ----

  pure def floorOf(s: State, x: int): int = {
    val live = PIDS.filter(p => s.procs.get(p).pc != "done")
    live.fold(s.clock, (a, p) => {
      val m = s.procs.get(p)
      min2(a, max2(m.vrNew, m.coh.get(x))) })
  }

  pure def prune(s: State, x: int): List[Write] = {
    val h = s.mem.get(x)
    val f = floorOf(s, x)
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
        if (m.pc == "done") { ...m, vrNew: 0, coh: LOCS.mapBy(x => 0) }
        else { ...m, vrNew: r(m.vrNew), refv: r(m.refv), tlv: r(m.tlv),
                     coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  // ====================== initial memory ======================

  // F: node 1 alone, numbered FIRST.  Q: node 2 alone, the next number
  pure def first(x: int): int =
    if (x == ID) FIRST + 2
    else if (Set(FHL, FTL, nx(1)).contains(x)) 1
    else if (Set(FHH, FTH, gn(1)).contains(x)) FIRST
    else if (Set(HLO, TLO, nx(2)).contains(x)) 2
    else if (Set(HHI, THI, gn(2)).contains(x)) FIRST + 1
    else 0

  var s: State

  action init = {
    s' = {
      mem: LOCS.mapBy(x => [{ ts: 1, v: first(x) }]),
      clock: 2,
      procs: PIDS.mapBy(p => {
        pc: "next", at: 0, node: 0, gen: 0, ref: 0, refv: 0, cnt: 0, nxt: 0,
        tl: 0, tlv: 0, th: 0, al: 0, ah: 0, lst: "F", vrNew: 1, coh: LOCS.mapBy(x => 1) }),
      added: Set(), reused: Set(), faults: Set(),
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
        s' = canon(advance(s, p, k)),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  val noFault = s.faults == Set()

  /// If a tail names a node that is the last of its list, it has the number that
  /// the node has.  Otherwise no swap on that node or that tail succeeds again,
  /// and every add_end to the list spins for ever.
  val tailRight = Set("F", "Q").forall(l => {
    val t = now(s, tailOf(l))
    bad(t) or now(s, nx(t)) != t or now(s, gn(t)) == now(s, tcntOf(l))
  })

  /// The nodes from a list's head on.
  def walk(l: str): Set[int] =
    1.to(NN).fold({ n: now(s, headOf(l)), seen: Set() }, (a, _) =>
      if (bad(a.n) or a.seen.contains(a.n)) a
      else { n: now(s, nx(a.n)), seen: a.seen.union(Set(a.n)) }).seen

  /// No node is on both lists.
  val apart = walk("F").intersect(walk("Q")) == Set()

  /// Every node added is on its list, unless it was taken off it again.
  val kept = s.added.forall(e =>
    walk(e._1).contains(e._2) or (e._1 == "F" and s.reused.contains(e._2)))

  val safety = and { noFault, tailRight, apart, kept }

  // witnesses: violated when the runs get as far as they should
  val neverReused = not(quiescent and s.reused.contains(1))
  val neverHelping = PIDS.forall(p => s.procs.get(p).pc != "A8")
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// ---- one process frees while another frees and uses the first spare node again ----

module nlw_first_before {
  import node_lists_wm(NP = 2, SCRIPT = Map(0 -> [("free", 3)], 1 -> [("free", 4), ("reuse", 0)]),
                       NN = 4, KMAX = 8, FIRST = 0, HELP_OR = true).*
}

module nlw_first {
  import node_lists_wm(NP = 2, SCRIPT = Map(0 -> [("free", 3)], 1 -> [("free", 4), ("reuse", 0)]),
                       NN = 4, KMAX = 8, FIRST = 1, HELP_OR = true).*
}

// ---- processes add to one list, and help each other ----

module nlw_help_before {
  import node_lists_wm(NP = 2, SCRIPT = Map(0 -> [("add", 3)], 1 -> [("add", 4)]),
                       NN = 4, KMAX = 8, FIRST = 1, HELP_OR = false).*
}

module nlw_help {
  import node_lists_wm(NP = 2, SCRIPT = Map(0 -> [("add", 3)], 1 -> [("add", 4)]),
                       NN = 4, KMAX = 8, FIRST = 1, HELP_OR = true).*
}

module nlw_help_3p {
  import node_lists_wm(NP = 3, SCRIPT = Map(0 -> [("add", 3)], 1 -> [("add", 4)], 2 -> [("add", 5)]),
                       NN = 5, KMAX = 8, FIRST = 1, HELP_OR = true).*
}

// ---- both processes free and reuse; and the three calls, one process each ----

module nlw_both {
  import node_lists_wm(NP = 2, SCRIPT = Map(0 -> [("free", 3), ("reuse", 0)], 1 -> [("free", 4), ("reuse", 0)]),
                       NN = 4, KMAX = 8, FIRST = 1, HELP_OR = true).*
}

module nlw_3p {
  import node_lists_wm(NP = 3, SCRIPT = Map(0 -> [("free", 3)], 1 -> [("free", 4)], 2 -> [("reuse", 0)]),
                       NN = 4, KMAX = 8, FIRST = 1, HELP_OR = true).*
}

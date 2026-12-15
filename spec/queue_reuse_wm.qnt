// -*- mode: Bluespec; -*-
//
// shared_q under ARM weak memory, with node reuse: the free node list and
// the adaptive LIFO stack, which weak_mem.qnt leaves out.
//
// Kept (src/shared_q.c, src/shared_int.c):
//
//   alloc_idx_slots     realloc_pooled_mem on the free node list (gen and
//                       head read, tail check, remove_front), else a fresh
//                       node; memset of the node
//   enq_data            node value = item, then lifo_add or fifo_add, then
//                       the DEQ_SEM post
//   lifo_add            node[ 0 ], node[ 1 ] = STACK_HEAD, STACK_HD_CNT,
//                       DWCAS STACK_HEAD
//   add_end             as weak_mem.qnt
//   deq                 STACK_HEAD read: non-zero -> lifo_remove, else the
//                       HEAD / TAIL check, confirmed_empty, fifo_remove
//   lifo_remove         gen = STACK_HD_CNT, top = STACK_HEAD, data =
//                       top[ VALUE ], remove_top: re-read both, next =
//                       top[ 0 ], DWCAS, memset
//   fifo_remove         gen = HEAD_CNT, head = HEAD, TAIL check,
//                       next_item, remove_front (with its ORDER_READS())
//   freeing             add_end( node, FREE_TAIL ) after a removal
//
// Memory is the view-based model of weak_mem.qnt (Promising-ARM style, no
// promises), in the form used by split_alloc_wm.qnt: a plain load of x may
// return the last write at or before max( vrNew, coh[x], view of its
// address ), or any later one; DWCAS and the semaphore are acquire +
// release; ORDER_READS() raises vrNew to the newest write the thread has
// seen or made.
//
// A node's past.  Node reuse needs a node to go round the free list and
// back, which takes more steps than TLC can explore.  SEED starts the model
// just after such a past instead, as memory histories (timestamp 0 is the
// past, 1 the present):
//
//   "none"  no past: every node starts unused
//   "lifo"  node 2 was on top of the stack with an item (STALE) at
//           timestamp 0.  Since then that item was removed by another
//           dequeuer, node 2 freed, reused for item Z and pushed again: it
//           is on top now
//   "fifo"  node 2 was the head (dummy) of the item queue with node 3 after
//           it carrying STALE.  Since then STALE was removed, node 2 freed,
//           reused and appended, and the items before it removed: node 2 is
//           the head again, with node 4 carrying Z after it
//
// With a seed, the first dequeuer starts inside deq() holding a DEQ_SEM
// token it took at timestamp 0 (tokens are interchangeable: the dequeuer
// that removed STALE took the one posted for Z), and has seen nothing
// since.  It may read the old writes wherever nothing orders its loads after
// newer ones, as ARM allows.  A removal that returns STALE has returned an
// item from a node's previous life: a duplicate, with Z lost.
//
// Switches for the C:
//   LIFO        enqueue with lifo_add (else fifo_add)
//   STACK_OR    ORDER_READS() in lifo_remove after reading gen and top
//   HEAD_OR     ORDER_READS() in fifo_remove after reading gen and head
//
module queue_reuse_wm {

  const NE: int        // enqueuing threads
  const ND: int        // dequeuing threads
  const ITEMS: int     // items per enqueuer
  const NN: int        // node ids
  const KMAX: int
  const SEED: str
  const LIFO: bool
  const STACK_OR: bool
  const HEAD_OR: bool

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    sent: int,               // enqueuer: items added
    tries: int,              // dequeuer: items removed
    node: int,               // node being added or freed
    gen: int,
    ref: int, refv: int,     // head / top as read, and the view
    nxt: int, nxtv: int,
    tl: int, tlv: int, th: int, al: int, ah: int,
    data: int,
    ret: str,                // where add_end / remove_front return to
    lst: str,                // which list: "Q" item queue, "F" free list
    vrNew: int,
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    fresh: int,              // next never-used node (alloc_new_data)
    procs: int -> Proc,
    removed: List[int],
    emptySeen: bool,
    stale: int,
    faults: Set[str],
  }

  pure val PIDS = 0.to(NE + ND - 1)
  pure val STALE = 999
  pure def isEnq(p: int): bool = p < NE
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  // locations
  pure val ID = 0
  pure val SEM = 1
  pure val HLO = 2
  pure val HHI = 3
  pure val TLO = 4
  pure val THI = 5
  pure val FHL = 6
  pure val FHH = 7
  pure val FTL = 8
  pure val FTH = 9
  pure val SHL = 10
  pure val SHH = 11
  pure def nx(n: int): int = 100 + 10 * n
  pure def gn(n: int): int = 101 + 10 * n
  pure def vl(n: int): int = 103 + 10 * n
  pure val NOLOC = -1
  pure val LOCS: Set[int] =
    0.to(11).union(1.to(NN).map(n => Set(nx(n), gn(n), vl(n))).flatten())

  pure def headOf(l: str): int = if (l == "Q") HLO else FHL
  pure def hcntOf(l: str): int = if (l == "Q") HHI else FHH
  pure def tailOf(l: str): int = if (l == "Q") TLO else FTL
  pure def tcntOf(l: str): int = if (l == "Q") THI else FTH

  pure def itemId(p: int, k: int): int = (p + 1) * 100 + k + 1
  pure val Z = 50
  pure val ALL_ITEMS: Set[int] =
    tuples(0.to(NE - 1), 0.to(ITEMS - 1)).map(t => itemId(t._1, t._2))
      .union(if (SEED == "none") Set() else Set(Z))

  // removals each dequeuer makes; the first also removes Z
  pure def quota(p: int): int =
    NE * ITEMS / ND + (if (p == NE and SEED != "none") 1 else 0)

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

  // plain stores, in program order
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
    // realloc_pooled_mem / fifo_remove
    if (pc == "R1") (hcntOf(L), 0)
    else if (pc == "R2") (headOf(L), 0)
    else if (pc == "R3") (tailOf(L), 0)
    else if (pc == "N1") (if (bad(me.ref)) NOLOC else nx(me.ref), me.refv)
    else if (pc == "N2") (if (bad(me.nxt)) NOLOC else vl(me.nxt), me.nxtv)
    // remove_front
    else if (pc == "RF1") (tailOf(L), 0)
    else if (pc == "RF2") (if (bad(me.ref)) NOLOC else nx(me.ref), me.refv)
    // lifo_add
    else if (pc == "LA1") (SHL, 0)
    else if (pc == "LA2") (SHH, 0)
    // add_end
    else if (pc == "AE4") (tailOf(L), 0)
    else if (pc == "AE4h") (tcntOf(L), 0)
    else if (pc == "AE5" or pc == "AE7") (if (bad(me.tl)) NOLOC else nx(me.tl), me.tlv)
    else if (pc == "AE7h") (if (bad(me.tl)) NOLOC else gn(me.tl), me.tlv)
    // deq
    else if (pc == "Q1" or pc == "X1") (SHL, 0)
    else if (pc == "Q2" or pc == "X2") (HLO, 0)
    else if (pc == "Q3" or pc == "X3") (TLO, 0)
    // lifo_remove / remove_top
    else if (pc == "S1" or pc == "S5") (SHH, 0)
    else if (pc == "S2" or pc == "S4") (SHL, 0)
    else if (pc == "S3") (if (bad(me.ref)) NOLOC else vl(me.ref), me.refv)
    else if (pc == "S6") (if (bad(me.ref)) NOLOC else nx(me.ref), me.refv)
    else (NOLOC, 0)
  }

  pure def choices(s: State, p: int): int = {
    val l = loadOf(s, p)
    if (l._1 == NOLOC) 1 else cands(s, s.procs.get(p), l._1, l._2).length()
  }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    pc != "done" and (pc == "D0" implies now(s, SEM) > 0)
  }

  pure def clear(me: Proc, pc: str): Proc =
    { ...me, pc: pc, gen: 0, ref: 0, refv: 0, nxt: 0, nxtv: 0, tl: 0, tlv: 0, th: 0,
      al: 0, ah: 0, data: 0 }

  // a dequeuer has removed an item; its node goes on the free list
  pure def gotItem(s: State, p: int, me: Proc, node: int): State =
    { ...s, removed: s.removed.append(me.data) }
      .upd(p, { ...me, pc: "AE1", node: node, lst: "F", ret: "DQ" })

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

    // ================= enqueue =================
    if (pc == "E0")
      // alloc_idx_slots -> realloc_pooled_mem( FREE_HEAD, ... )
      s.upd(p, { ...me, pc: "R1", lst: "F" })

    // ---- realloc_pooled_mem / fifo_remove: read gen, head, tail ----
    else if (pc == "R1")
      s0.upd(p, { ...me, pc: "R2", gen: v })
    else if (pc == "R2") {
      val m = { ...me, ref: v, refv: vw }
      s0.upd(p, { ...(if (L == "Q" and HEAD_OR) fence(m) else m), pc: "R3" })
    }
    else if (pc == "R3")
      if (me.ref != v) s0.upd(p, { ...me, pc: if (L == "F") "RF0" else "N1" })
      else if (L == "F") s0.upd(p, { ...me, pc: "NEW" })   // pool empty
      else s0.upd(p, { ...me, pc: "Q1" })                  // fifo_remove: try again

    // ---- next_item ----
    else if (pc == "N1")
      s0.flt(bad(me.ref), "next_item: head is not a node")
        .upd(p, { ...me, nxt: v, nxtv: vw,
                  pc: if (bad(me.ref) or v <= 0 or v == me.ref) "Q1" else "N2" })
    else if (pc == "N2")
      s0.flt(bad(me.nxt), "next_item: next is not a node")
        .upd(p, { ...me, data: v, pc: if (bad(me.nxt) or v == 0) "Q1" else "RF0" })

    // ---- remove_front( ref, gen, head, tail ) ----
    else if (pc == "RF0")
      s.upd(p, { ...fence(me), pc: "RF1" })
    else if (pc == "RF1")
      s0.upd(p, if (bad(me.ref) or me.ref == v) { ...me, pc: if (L == "F") "R1" else "Q1" }
                else { ...me, pc: "RF2" })
    else if (pc == "RF2")
      s0.upd(p, if (v == me.ref) { ...me, pc: if (L == "F") "R1" else "Q1" }
                else { ...me, pc: "RF3", nxt: v })
    else if (pc == "RF3") {
      val r = dwcas(s, me, headOf(L), hcntOf(L), me.ref, me.gen, me.nxt, me.gen + 1)
      if (r.ok) {
        // memset( &array[ ref ], 0, 2 << SZ_SHIFT )
        val z = stores(r.s, r.me, [(nx(me.ref), 0), (gn(me.ref), 0)])
        if (L == "F") z.s.upd(p, { ...z.me, pc: "E1", node: me.ref })
        else gotItem(z.s, p, z.me, me.ref)
      }
      else r.s.upd(p, { ...r.me, pc: if (L == "F") "R1" else "Q1" })
    }

    // ---- alloc_new_data ----
    else if (pc == "NEW")
      if (s.fresh > NN) s.flt(true, "model bound NN is too small").upd(p, { ...me, pc: "done" })
      else { ...s, fresh: s.fresh + 1 }.upd(p, { ...me, pc: "E1", node: s.fresh })

    // ---- memset the node, set its value ----
    else if (pc == "E1") {
      val n = me.node
      val z = stores(s, me, [(nx(n), 0), (gn(n), 0), (vl(n), 0), (vl(n), itemId(p, me.sent))])
      z.s.upd(p, { ...z.me, pc: if (LIFO) "LA1" else "AE1", lst: "Q", ret: "EQ" })
    }

    // ---- lifo_add ----
    else if (pc == "LA1")
      s0.upd(p, { ...me, pc: "LA2", tl: v })
    else if (pc == "LA2") {
      val z = stores(s0, { ...me, th: v }, [(nx(me.node), me.tl), (gn(me.node), v)])
      z.s.upd(p, { ...z.me, pc: "LA3" })
    }
    else if (pc == "LA3") {
      val r = dwcas(s, me, SHL, SHH, me.tl, me.th, me.node, me.th + 1)
      r.s.upd(p, { ...r.me, pc: if (r.ok) "EQ" else "LA1" })
    }

    // ---- add_end( node, tail ) ----
    else if (pc == "AE1") {
      val g = now(s, ID)
      val r = rmw(s, me, ID, g + 1)
      val z = stores(r.s, { ...r.me, gen: g }, [(nx(me.node), me.node), (gn(me.node), g)])
      z.s.upd(p, { ...z.me, pc: "AE4" })
    }
    else if (pc == "AE4")
      s0.upd(p, { ...me, pc: "AE4h", tl: v, tlv: vw })
    else if (pc == "AE4h")
      s0.upd(p, { ...me, pc: "AE5", th: v })
    else if (pc == "AE5")
      s0.flt(bad(me.tl), "add_end: tail is not a node")
        .upd(p, { ...me, pc: if (not(bad(me.tl)) and me.tl == v) "AE6" else "AE7" })
    else if (pc == "AE6")
      if (bad(me.tl)) s.upd(p, { ...me, pc: "AE4" })
      else {
        val r = dwcas(s, me, nx(me.tl), gn(me.tl), me.tl, me.th, me.node, me.gen)
        r.s.upd(p, { ...r.me, pc: if (r.ok) "AE6b" else "AE4" })
      }
    else if (pc == "AE6b") {
      val r = dwcas(s, me, tailOf(L), tcntOf(L), me.tl, me.th, me.node, me.gen)
      r.s.upd(p, { ...r.me, pc: me.ret })
    }
    else if (pc == "AE7")
      s0.upd(p, { ...me, pc: "AE7h", al: v })
    else if (pc == "AE7h")
      s0.upd(p, { ...me, pc: "AE8", ah: v })
    else if (pc == "AE8") {
      val r = dwcas(s, me, tailOf(L), tcntOf(L), me.tl, me.th, me.al, me.ah)
      r.s.upd(p, { ...r.me, pc: "AE4" })
    }

    else if (pc == "EQ") {
      // sem_post( DEQ_SEM )
      val r = rmw(s, me, SEM, now(s, SEM) + 1)
      val n = me.sent + 1
      r.s.upd(p, { ...clear(r.me, if (n == ITEMS) "done" else "E0"), sent: n })
    }

    // ================= dequeue =================
    else if (pc == "D0") {
      // sem_wait( DEQ_SEM )
      val r = rmw(s, me, SEM, now(s, SEM) - 1)
      r.s.upd(p, { ...r.me, pc: "Q1", lst: "Q" })
    }
    else if (pc == "Q1")
      // if ( array[ STACK_HEAD ] == 0 )
      s0.upd(p, { ...me, pc: if (v == 0) "Q2" else "S1" })
    else if (pc == "Q2")
      s0.upd(p, { ...me, pc: "Q3", ref: v })
    else if (pc == "Q3")
      s0.upd(p, { ...me, pc: if (me.ref == v) "X0" else "R1" })
    // ---- confirmed_empty ----
    else if (pc == "X0")
      s.upd(p, { ...me, pc: "X1" })
    else if (pc == "X1")
      s0.upd(p, if (v != 0) { ...me, pc: "Q1" } else { ...fence(me), pc: "X2" })
    else if (pc == "X2")
      s0.upd(p, { ...fence({ ...me, ref: v }), pc: "X3" })
    else if (pc == "X3")
      if (me.ref == v) {
        // SH_ERR_EMPTY with a token held: post it back, the caller tries again
        val r = rmw({ ...s0, emptySeen: true }, me, SEM, now(s, SEM) + 1)
        r.s.upd(p, clear(r.me, "D0"))
      } else s0.upd(p, { ...me, pc: "Q1" })

    // ---- lifo_remove ----
    else if (pc == "S1")
      s0.upd(p, { ...me, pc: "S2", gen: v })
    else if (pc == "S2") {
      val m = { ...me, ref: v, refv: vw }
      s0.upd(p, if (v == 0) { ...me, pc: "Q1" }
                else { ...(if (STACK_OR) fence(m) else m), pc: "S3" })
    }
    else if (pc == "S3")
      s0.flt(bad(me.ref), "lifo_remove: top is not a node")
        .upd(p, { ...me, data: v, pc: if (bad(me.ref) or v == 0) "Q1" else "S4" })
    // ---- remove_top ----
    else if (pc == "S4")
      s0.upd(p, { ...me, pc: if (v == me.ref) "S5" else "Q1" })
    else if (pc == "S5")
      s0.upd(p, { ...me, pc: if (v == me.gen) "S6" else "Q1" })
    else if (pc == "S6")
      s0.upd(p, { ...me, pc: "S7", nxt: v })
    else if (pc == "S7") {
      val r = dwcas(s, me, SHL, SHH, me.ref, me.gen, me.nxt, me.gen + 1)
      if (r.ok) {
        val z = stores(r.s, r.me, [(nx(me.ref), 0), (gn(me.ref), 0)])
        gotItem(z.s, p, z.me, me.ref)
      }
      else r.s.upd(p, { ...r.me, pc: "Q1" })
    }

    else if (pc == "DQ") {
      val n = me.tries + 1
      s.upd(p, { ...clear(me, if (n == quota(p)) "done" else "D0"), tries: n, lst: "Q" })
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
        { ...m, vrNew: r(m.vrNew), refv: r(m.refv), nxtv: r(m.nxtv), tlv: r(m.tlv),
                coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  // ====================== initial memory ======================

  // the present (timestamp 1)
  pure def present(x: int): int =
    if (x == ID) 1
    else if (SEED == "none")
      // item queue: dummy 1; free list: dummy 2; stack empty
      (if (x == HLO or x == TLO or x == nx(1)) 1
       else if (x == FHL or x == FTL or x == nx(2)) 2
       else 0)
    else if (SEED == "lifo")
      // item queue: dummy 1; free list: dummy 3; stack: node 2 carrying Z
      (if (x == HLO or x == TLO or x == nx(1)) 1
       else if (x == FHL or x == FTL or x == nx(3)) 3
       else if (x == SHL) 2
       else if (x == SHH) 3
       else if (x == vl(2)) Z
       else 0)
    else
      // item queue: dummy 2, then node 4 carrying Z; free list: dummy 3
      (if (x == HLO) 2
       else if (x == HHI) 7
       else if (x == nx(2) or x == TLO or x == nx(4)) 4
       else if (x == vl(4)) Z
       else if (x == FHL or x == FTL or x == nx(3)) 3
       else if (x == vl(3)) STALE
       else 0)

  // the past (timestamp 0), where it differs
  pure def past(x: int): int =
    if (SEED == "lifo" and x == SHH) 1
    else if (SEED == "lifo" and x == vl(2)) STALE
    else if (SEED == "fifo" and x == HHI) 5
    else if (SEED == "fifo" and x == nx(2)) 3
    else if (SEED == "fifo" and x == TLO) 3
    else present(x)

  pure val FIRST_FRESH = if (SEED == "none") 3 else 5

  // locations written again since the past with the value they had then
  // (node 2 left the stack or queue and came back): two writes, not one
  pure val REWRITTEN: Set[int] =
    if (SEED == "lifo") Set(SHL, nx(2))
    else if (SEED == "fifo") Set(HLO)
    else Set()

  var s: State

  action init = {
    s' = {
      mem: LOCS.mapBy(x =>
        if (past(x) == present(x) and not(REWRITTEN.contains(x))) [{ ts: 1, v: present(x) }]
        else [{ ts: 0, v: past(x) }, { ts: 1, v: present(x) }]),
      clock: 2,
      fresh: FIRST_FRESH,
      procs: PIDS.mapBy(p => {
        pc: if (isEnq(p)) (if (ITEMS > 0) "E0" else "done")
            else if (p == NE and SEED != "none") "Q1" else "D0", sent: 0, tries: 0, node: 0, gen: 0,
        ref: 0, refv: 0, nxt: 0, nxtv: 0, tl: 0, tlv: 0, th: 0, al: 0, ah: 0, data: 0,
        ret: "", lst: "Q",
        // the stalled dequeuer has seen only the past; others the present
        vrNew: if (p == NE and SEED != "none") 0 else 1,
        coh: LOCS.mapBy(x => if (p == NE and SEED != "none") 0 else 1) }),
      removed: [],
      emptySeen: false,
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
        s' = canon(if (k < choices(s, p) - 1) { ...nx1, stale: 1 } else nx1),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  val removedSet = s.removed.foldl(Set(), (a, x) => a.union(Set(x)))

  val noFault = s.faults == Set()

  /// No removal returns a node's value from a previous life.
  val noStaleData = not(removedSet.contains(STALE))

  /// Only items added are removed, each once.
  val noDuplicates = and {
    s.removed.length() == removedSet.size(),
    removedSet.subseteq(ALL_ITEMS.union(Set(STALE))),
  }

  /// Once everything has stopped, every item has been removed.
  val noLoss = quiescent implies removedSet == ALL_ITEMS

  /// A remove that got past DEQ_SEM never reports an empty queue.
  val noSpuriousEmpty = not(s.emptySeen)

  val safety = and { noFault, noStaleData, noDuplicates, noLoss, noSpuriousEmpty }

  val neverStale = s.stale == 0
  val neverReused = s.removed.length() == 0
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// ---- the code as it is now ----

// the stalled dequeuer alone
module qrw_lifo_now {
  import queue_reuse_wm(NE = 0, ND = 1, ITEMS = 0, NN = 5, KMAX = 8, SEED = "lifo",
                        LIFO = true, STACK_OR = false, HEAD_OR = false).*
}

module qrw_fifo_now {
  import queue_reuse_wm(NE = 0, ND = 1, ITEMS = 0, NN = 5, KMAX = 8, SEED = "fifo",
                        LIFO = false, STACK_OR = false, HEAD_OR = false).*
}

// ---- with ORDER_READS() after the gen and head / top reads ----

module qrw_lifo_fix {
  import queue_reuse_wm(NE = 0, ND = 1, ITEMS = 0, NN = 5, KMAX = 8, SEED = "lifo",
                        LIFO = true, STACK_OR = true, HEAD_OR = true).*
}

module qrw_fifo_fix {
  import queue_reuse_wm(NE = 0, ND = 1, ITEMS = 0, NN = 5, KMAX = 8, SEED = "fifo",
                        LIFO = false, STACK_OR = true, HEAD_OR = true).*
}

// with an enqueuer adding (reusing nodes from the free list) and a second
// dequeuer
module qrw_lifo_fix_e2d {
  import queue_reuse_wm(NE = 1, ND = 2, ITEMS = 2, NN = 7, KMAX = 8, SEED = "lifo",
                        LIFO = true, STACK_OR = true, HEAD_OR = true).*
}

module qrw_fifo_fix_e2d {
  import queue_reuse_wm(NE = 1, ND = 2, ITEMS = 2, NN = 7, KMAX = 8, SEED = "fifo",
                        LIFO = false, STACK_OR = true, HEAD_OR = true).*
}

// one fix only
module qrw_lifo_headonly {
  import queue_reuse_wm(NE = 0, ND = 1, ITEMS = 0, NN = 5, KMAX = 8, SEED = "lifo",
                        LIFO = true, STACK_OR = false, HEAD_OR = true).*
}

module qrw_fifo_stackonly {
  import queue_reuse_wm(NE = 0, ND = 1, ITEMS = 0, NN = 5, KMAX = 8, SEED = "fifo",
                        LIFO = false, STACK_OR = true, HEAD_OR = false).*
}

// no past: reuse only as the run makes it
module qrw_lifo_none {
  import queue_reuse_wm(NE = 1, ND = 2, ITEMS = 2, NN = 6, KMAX = 8, SEED = "none",
                        LIFO = true, STACK_OR = false, HEAD_OR = false).*
}

module qrw_fifo_none {
  import queue_reuse_wm(NE = 1, ND = 2, ITEMS = 2, NN = 6, KMAX = 8, SEED = "none",
                        LIFO = false, STACK_OR = false, HEAD_OR = false).*
}

// -*- mode: Bluespec; -*-
//
// Quint model of a reduced shared_q under an ARM-like weak memory model.
//
// The other models in this directory are sequentially consistent: a read
// always returns the latest value written.  Here a plain load may return an
// older value, within the limits ARMv8 places on that.
//
// ---------------------------------------------------------------------------
// Memory model
// ---------------------------------------------------------------------------
//
// A view-based model in the style of Promising-ARM (Pulte et al., PLDI 2019),
// without promises:
//
//   - memory keeps every write, each with a global timestamp
//   - a thread carries views (timestamps) that bound how stale a load may be:
//       vrNew     lower bound on every later load; raised by acquire loads
//       vRel      timestamp of the thread's latest release store
//       coh[x]    coherence: the newest write to x the thread has seen
//       vrOld     the newest write the thread has seen or made anywhere
//     and every loaded value carries the view at which it was read
//   - a plain load of x with bound B = max( view of the address, vrNew,
//     coh[x] ) may return the last write to x at or before B, or any later
//     write.  It does not raise vrNew, so two independent loads may observe
//     memory "out of order".
//   - a load whose address came from an earlier load cannot be older than
//     that earlier load (address dependency)
//   - an atomic read-modify-write (CAS, DWCAS, AFA) reads the latest write
//     and appends its own.  With __ATOMIC_ACQ_REL the read is an acquire
//     (raises vrNew) and the write a release (sets vRel).
//   - sem_wait / sem_post are modelled as acquire/release read-modify-writes
//   - ORDER_READS() (a full fence, DMB, on ARM) raises vrNew to vrOld, so
//     every later load is at least as new as anything seen before the fence
//
// What this does NOT cover, compared with real ARMv8:
//
//   - no promises: a thread's stores take effect in program order, and there
//     is no load buffering (a load never sees a value "from the future")
//   - a failing CAS is assumed to have read the latest value
//   - the compiler: plain accesses to shared slots are data races in C, and
//     a compiler may reorder or duplicate them.  This models the hardware.
//
// ---------------------------------------------------------------------------
// Reduced queue
// ---------------------------------------------------------------------------
//
// Kept (src/shared_q.c, src/shared_int.c): shr_q_add_wait's add_end with the
// ID_CNTR generation, deq / fifo_remove / next_item / remove_front, and the
// DEQ_SEM gate.
//
// Left out: the free node list (each item gets a fresh node), the LIFO stack,
// COUNT and ENQ_SEM (both are extra synchronisation points, so leaving them
// out only allows more behaviours), data slots and extents.
//
// To stand in for node recycling, every unused node starts with a non-zero
// "previous life" value in its value word.  The enqueuer zeroes the node and
// then stores the item, as realloc_pooled_mem and enq_data do.  A dequeuer
// that ever returns the previous-life value has read stale node contents.
//
module weak_mem {

  const NE: int        // enqueuing threads
  const ND: int        // dequeuing threads
  const ITEMS: int     // items added by each enqueuer
  const KMAX: int      // model bound: most writes one load may choose between, less 1

  // DEP:  loads are ordered after the load that produced their address.
  //       true is ARMv8.  false shows what the algorithm would do without
  //       that guarantee (what C11 allows for memory_order_relaxed).
  // SYNC: CAS / DWCAS / AFA are acquire + release (__ATOMIC_ACQ_REL), as in
  //       src/shared_int.h.  false makes them atomic but otherwise relaxed.
  const DEP: bool
  const SYNC: bool

  // FIX_EMPTY: deq() confirms an apparently empty queue with ordered reads
  //       (read HEAD, ORDER_READS(), read TAIL) before returning SH_ERR_EMPTY.
  //       true is the code as it is now; false is the code before that fix,
  //       which can report empty from a stale TAIL.
  const FIX_EMPTY: bool

  // FIX_SELF: remove_front and next_item treat a node whose next pointer
  //       points to itself as the last node and refuse to remove it, instead
  //       of relying only on a comparison with TAIL, which may be stale.
  //       true is the code as it is now; false is the code before that fix.
  const FIX_SELF: bool

  // FIX_TAIL: remove_front orders its TAIL read after the HEAD read that
  //       produced ref (ORDER_READS(), a fence on ARM), so the tail check
  //       cannot pass on a TAIL older than that HEAD.
  //       true is the code as it is now; false is the code before that fix.
  const FIX_TAIL: bool

  // EXTRA:    DEQ_SEM tokens with no item behind them, as shr_q_prod leaves.
  // DTRIES:   remove calls each dequeuer makes (a call may return empty).
  // FREELIST: model the free node list instead of the item queue: the same
  //           add_end / remove_front, but no semaphore, no value word, and
  //           "enqueuers" push nodes while "dequeuers" pop them, as
  //           realloc_pooled_mem does.
  const EXTRA: int
  const DTRIES: int
  const FREELIST: bool

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    slot: int,    // node being added
    gen: int,     // generation: new id for adds, head counter for removes
    ref: int,     // node read from HEAD
    refv: int,    //   and the view it was read at
    nxt: int,     // next pointer read from a node
    nxtv: int,    //   and the view it was read at
    tl: int,      // tail_before.low
    tlv: int,     //   and the view it was read at
    th: int,      // tail_before.high
    al: int,      // tail_after.low
    ah: int,      // tail_after.high
    data: int,    // item read from the node about to be removed
    sent: int,
    tries: int,   // dequeuer: remove calls completed
    vrNew: int,
    vRel: int,
    vrOld: int,   // newest timestamp the thread has observed or written
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],   // every write to each location, oldest first
    clock: int,                // next timestamp
    procs: int -> Proc,
    // ---- ghost state ----
    removed: List[int],
    emptySeen: bool,
    faults: Set[str],
  }

  pure val NN = 1 + NE * ITEMS          // node 1 is the initial dummy
  pure val PIDS = 0.to(NE + ND - 1)
  pure val STALE = 999                  // "previous life" value of unused nodes

  // locations
  pure val ID = 0                       // ID_CNTR
  pure val SEM = 1                      // DEQ_SEM
  pure val HLO = 2                      // HEAD
  pure val HHI = 3                      // HEAD_CNT
  pure val TLO = 4                      // TAIL
  pure val THI = 5                      // TAIL_CNT
  pure def nx(n: int): int = 10 * n         // node n, next
  pure def gn(n: int): int = 10 * n + 1     // node n, generation
  pure def vl(n: int): int = 10 * n + 2     // node n, value
  pure val NOLOC = -1

  pure val LOCS: Set[int] =
    0.to(5).union(1.to(NN).map(n => Set(nx(n), gn(n), vl(n))).flatten())

  pure def itemId(p: int, k: int): int = (p + 1) * 100 + k + 1
  pure def producerOf(id: int): int = id / 100
  pure def nodeOf(p: int, k: int): int = 2 + p * ITEMS + k
  pure val ALL_ITEMS: Set[int] =
    tuples(0.to(NE - 1), 0.to(ITEMS - 1)).map(t => itemId(t._1, t._2))

  pure def bad(n: int): bool = or { n < 1, n > NN }
  pure def max2(a: int, b: int): int = if (a > b) a else b

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def latest(s: State, x: int): Write = {
    val h = s.mem.get(x)
    h[h.length() - 1]
  }

  // ---- plain load ----

  // the writes to x a thread may read, given the view of the address
  pure def cands(s: State, me: Proc, x: int, va: int): List[Write] = {
    val h = s.mem.get(x)
    val bound = max2(max2(if (DEP) va else 0, me.vrNew), me.coh.get(x))
    val start = h.indices().filter(i => h[i].ts <= bound)
                 .fold(0, (a, i) => if (i > a) i else a)
    h.slice(start, h.length())
  }

  // the location a thread's next step loads and the view of its address;
  // NOLOC if the step is not a plain load
  pure def loadOf(me: Proc): (int, int) = {
    val pc = me.pc
    if (pc == "D2" or pc == "F2" or pc == "DX2") (HLO, 0)
    else if (pc == "F1") (HHI, 0)
    else if (pc == "D3" or pc == "F3" or pc == "RF1" or pc == "AE4" or pc == "DX4") (TLO, 0)
    else if (pc == "AE4h") (THI, 0)
    else if (pc == "F4" or pc == "RF2") (if (bad(me.ref)) NOLOC else nx(me.ref), me.refv)
    else if (pc == "F5") (if (bad(me.nxt)) NOLOC else vl(me.nxt), me.nxtv)
    else if (pc == "AE5" or pc == "AE7") (if (bad(me.tl)) NOLOC else nx(me.tl), me.tlv)
    else if (pc == "AE7h") (if (bad(me.tl)) NOLOC else gn(me.tl), me.tlv)
    else (NOLOC, 0)
  }

  pure def choices(s: State, p: int): int = {
    val me = s.procs.get(p)
    val l = loadOf(me)
    if (l._1 == NOLOC) 1 else cands(s, me, l._1, l._2).length()
  }

  // ---- stores and atomics ----

  // append a write; the caller records coherence for the writing thread
  pure def wr(s: State, x: int, v: int, ts: int): State =
    { ...s, mem: s.mem.setBy(x, h => h.append({ ts: ts, v: v })) }

  // single-word atomic read-modify-write, storing f(old).  sync says whether
  // it is acquire + release.
  pure def rmw(s: State, me: Proc, x: int, newVal: int, sync: bool)
      : { s: State, me: Proc } = {
    val old = latest(s, x)
    val ts = s.clock
    val acq = if (sync) max2(max2(me.vrNew, me.vRel), old.ts) else me.vrNew
    { s: { ...wr(s, x, newVal, ts), clock: ts + 1 },
      me: { ...me, vrNew: acq, vRel: if (sync) ts else me.vRel, coh: me.coh.set(x, ts),
            vrOld: max2(me.vrOld, ts) } }
  }

  // DWCAS on the two words lo, hi
  pure def dwcas(s: State, me: Proc, lo: int, hi: int,
                 expLo: int, expHi: int, newLo: int, newHi: int)
      : { ok: bool, s: State, me: Proc } = {
    val a = latest(s, lo)
    val b = latest(s, hi)
    val ok = a.v == expLo and b.v == expHi
    val t = max2(a.ts, b.ts)
    val acq = if (SYNC) max2(max2(me.vrNew, me.vRel), t) else me.vrNew
    val ts = s.clock
    if (ok)
      { ok: true,
        s: { ...wr(wr(s, lo, newLo, ts), hi, newHi, ts), clock: ts + 1 },
        me: { ...me, vrNew: acq, vRel: if (SYNC) ts else me.vRel,
              coh: me.coh.set(lo, ts).set(hi, ts), vrOld: max2(me.vrOld, ts) } }
    else
      { ok: false, s: s,
        me: { ...me, vrNew: acq, vrOld: max2(me.vrOld, t),
              coh: me.coh.set(lo, max2(me.coh.get(lo), a.ts))
                         .set(hi, max2(me.coh.get(hi), b.ts)) } }
  }

  // first step of remove_front
  pure val RF_ENTRY = if (FIX_TAIL) "RF0" else "RF1"

  // where a failed removal attempt goes to try again
  pure val RETRY = if (FREELIST) "F1" else "D2"

  // a remove call has returned
  pure def called(me: Proc): Proc =
    { ...me, tries: me.tries + 1, pc: if (me.tries + 1 >= DTRIES) "done" else "D0" }

  // forget operation-local registers, keep the thread's views
  pure def rest(me: Proc, pc: str): Proc =
    { ...me, pc: pc, slot: 0, gen: 0, ref: 0, refv: 0, nxt: 0, nxtv: 0,
      tl: 0, tlv: 0, th: 0, al: 0, ah: 0, data: 0 }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    and { pc != "done", (pc == "D0" and not(FREELIST)) implies latest(s, SEM).v > 0 }
  }

  // one atomic step of thread p; k selects which admissible write a load reads
  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val l = loadOf(me0)
    val isLoad = l._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, l._1, l._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    // value loaded, the view it was read at, and the thread after the load
    val v = w.v
    val pre = max2(if (DEP) l._2 else 0, me0.vrNew)
    val vw = max2(pre, w.ts)
    val me = if (isLoad) { ...me0, coh: me0.coh.set(l._1, max2(me0.coh.get(l._1), vw)),
                                   vrOld: max2(me0.vrOld, vw) }
             else me0
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    // ================= shr_q_add_wait (reduced) =================
    if (pc == "E1")
      // alloc_idx_slots: memset( node, 0, IDX_SIZE )
      // enq_data: array[ node + VALUE_OFFSET ] = data_slot
      val n = nodeOf(p, me.sent)
      val t = s.clock
      { ...wr(wr(wr(s, nx(n), 0, t), gn(n), 0, t + 1), vl(n), itemId(p, me.sent), t + 2),
        clock: t + 3 }
        .upd(p, { ...me, pc: "AE1", slot: n, vrOld: max2(me.vrOld, t + 2),
                  coh: me.coh.set(nx(n), t).set(gn(n), t + 1).set(vl(n), t + 2) })

    // ---- add_end ----
    else if (pc == "AE1")
      // gen = AFA( &array[ ID_CNTR ], 1 )
      val g = latest(s, ID).v
      val r = rmw(s, me, ID, g + 1, SYNC)
      r.s.upd(p, { ...r.me, pc: "AE2", gen: g })
    else if (pc == "AE2")
      // array[ slot ] = slot; array[ slot + 1 ] = gen
      val t = s.clock
      { ...wr(wr(s, nx(me.slot), me.slot, t), gn(me.slot), me.gen, t + 1), clock: t + 2 }
        .upd(p, { ...me, pc: "AE4", vrOld: max2(me.vrOld, t + 1), coh: me.coh.set(nx(me.slot), t).set(gn(me.slot), t + 1) })
    else if (pc == "AE4")
      // DWORD tail_before = *( (DWORD *) &array[ tail ] )  -- low word
      s0.upd(p, { ...me, pc: "AE4h", tl: v, tlv: vw })
    else if (pc == "AE4h")
      //                                                    -- high word
      s0.upd(p, { ...me, pc: "AE5", th: v })
    else if (pc == "AE5")
      // if ( tail_before.low == array[ next ] )
      s0.flt(bad(me.tl), "add_end: tail_before.low is not a node")
        .upd(p, { ...me, pc: if (not(bad(me.tl)) and me.tl == v) "AE6" else "AE7" })
    else if (pc == "AE6")
      // DWCAS( &array[ next ], &tail_before, next_after )
      if (bad(me.tl)) s.upd(p, { ...me, pc: "AE4" })
      else {
        val r = dwcas(s, me, nx(me.tl), gn(me.tl), me.tl, me.th, me.slot, me.gen)
        r.s.upd(p, { ...r.me, pc: if (r.ok) "AE6b" else "AE4" })
      }
    else if (pc == "AE6b")
      // DWCAS( &array[ tail ], &tail_before, next_after ); return
      val r = dwcas(s, me, TLO, THI, me.tl, me.th, me.slot, me.gen)
      r.s.upd(p, { ...r.me, pc: "E4" })
    else if (pc == "AE7")
      // DWORD tail_after = *( (DWORD*) &array[ next ] )  -- low word
      s0.upd(p, { ...me, pc: "AE7h", al: v })
    else if (pc == "AE7h")
      //                                                  -- high word
      s0.upd(p, { ...me, pc: "AE8", ah: v })
    else if (pc == "AE8")
      // DWCAS( &array[ tail ], &tail_before, tail_after )
      val r = dwcas(s, me, TLO, THI, me.tl, me.th, me.al, me.ah)
      r.s.upd(p, { ...r.me, pc: "AE4" })

    else if (pc == "E4")
      // deq_release_gate: sem_post( DEQ_SEM )
      val r = if (FREELIST) { s: s, me: me } else rmw(s, me, SEM, latest(s, SEM).v + 1, true)
      r.s.upd(p, { ...rest(r.me, if (me.sent + 1 == ITEMS) "done" else "E1"),
                   sent: me.sent + 1 })

    // ================= shr_q_remove_wait (reduced) =================
    else if (pc == "D0")
      // deq_gate_blk: sem_wait( DEQ_SEM )
      // (the free node list has no gate: realloc_pooled_mem starts here)
      if (FREELIST) s.upd(p, { ...me, pc: "F1" })
      else {
        val r = rmw(s, me, SEM, latest(s, SEM).v - 1, true)
        r.s.upd(p, { ...r.me, pc: "D2" })
      }

    // ---- deq ----
    else if (pc == "D2")
      // long head = array[ HEAD ]
      s0.upd(p, { ...me, pc: "D3", ref: v })
    else if (pc == "D3")
      // if ( head == array[ TAIL ] ) return item;  -- SH_ERR_EMPTY
      if (me.ref != v) s0.upd(p, { ...me, pc: "F1" })
      else if (FIX_EMPTY) s0.upd(p, { ...me, pc: "DX1" })
      else { ...s0, emptySeen: true }.upd(p, { ...me, pc: "DE" })

    // ---- confirmed_empty ----
    else if (pc == "DX1")
      // ORDER_READS()   (the STACK_HEAD read before it is not modelled)
      s.upd(p, { ...me, pc: "DX2", vrNew: max2(me.vrNew, me.vrOld) })
    else if (pc == "DX2")
      // long head = array[ HEAD ]
      s0.upd(p, { ...me, pc: "DX3", ref: v })
    else if (pc == "DX3")
      // ORDER_READS()
      s.upd(p, { ...me, pc: "DX4", vrNew: max2(me.vrNew, me.vrOld) })
    else if (pc == "DX4")
      // return head == array[ TAIL ];  false => continue the loop in deq()
      if (me.ref == v) { ...s0, emptySeen: true }.upd(p, { ...me, pc: "DE" })
      else s0.upd(p, { ...me, pc: "D2" })
    else if (pc == "DE")
      // deq_release_gate after SH_ERR_EMPTY, then the caller tries again
      val r = rmw(s, me, SEM, latest(s, SEM).v + 1, true)
      r.s.upd(p, called(rest(r.me, "D0")))

    // ---- fifo_remove  (free list: the loop in realloc_pooled_mem) ----
    else if (pc == "F1")
      // gen = array[ HEAD_CNT ]
      s0.upd(p, { ...me, pc: "F2", gen: v })
    else if (pc == "F2")
      // head = array[ HEAD ]
      s0.upd(p, { ...me, pc: "F3", ref: v, refv: vw })
    else if (pc == "F3")
      // if ( head == array[ TAIL ] ) return 0
      // (free list: while ( node_alloc != array[ tail ] ), else pool is empty)
      if (FREELIST)
        s0.upd(p, if (me.ref == v) called(rest(me, "D0")) else { ...me, pc: RF_ENTRY, data: me.ref })
      else
        s0.upd(p, { ...me, pc: if (me.ref == v) "D2" else "F4" })
    else if (pc == "F4")
      // next_item: next = array[ slot ]; 0 or below HDR_END => return 0
      s0.flt(bad(me.ref), "next_item: head is not a node")
        .upd(p, { ...me, nxt: v, nxtv: vw,
                  pc: if (bad(me.ref) or v <= 0) "D2"
                      // if ( next == slot ) return 0  -- last node
                      else if (FIX_SELF and v == me.ref) "D2"
                      else "F5" })
    else if (pc == "F5")
      // return array[ next + VALUE_OFFSET ]
      s0.flt(bad(me.nxt), "next_item: next is not a node")
        .upd(p, { ...me, data: v, pc: if (bad(me.nxt) or v == 0) "D2" else RF_ENTRY })

    // ---- remove_front ----
    else if (pc == "RF0")
      // ORDER_READS()
      s.upd(p, { ...me, pc: "RF1", vrNew: max2(me.vrNew, me.vrOld) })
    else if (pc == "RF1")
      // if ( ref >= BASE && ref != array[ tail ] )
      s0.upd(p, { ...me, pc: if (bad(me.ref) or me.ref == v) RETRY else "RF2" })
    else if (pc == "RF2")
      // after.low = array[ ref ]
      // if ( after.low == ref ) return 0  -- last node
      s0.upd(p, { ...me, nxt: v, pc: if (FIX_SELF and v == me.ref) RETRY else "RF3" })
    else if (pc == "RF3")
      // DWCAS( &array[ head ], &before, after )
      val r = dwcas(s, me, HLO, HHI, me.ref, me.gen, me.nxt, me.gen + 1)
      if (r.ok)
        { ...r.s, removed: s.removed.append(me.data) }.upd(p, { ...r.me, pc: "RF4" })
      else
        r.s.upd(p, { ...r.me, pc: RETRY })
    else if (pc == "RF4")
      // memset( &array[ ref ], 0, 2 << SZ_SHIFT )
      val t = s.clock
      { ...wr(wr(s, nx(me.ref), 0, t), gn(me.ref), 0, t + 1), clock: t + 2 }
        .upd(p, called(rest({ ...me, vrOld: max2(me.vrOld, t + 1),
                              coh: me.coh.set(nx(me.ref), t).set(gn(me.ref), t + 1) }, "D0")))

    else s
  }

  // ====================== state machine ======================

  var s: State

  action init = {
    s' = {
      mem: LOCS.mapBy(x =>
        [{ ts: 0,
           v: if (x == SEM) EXTRA
              else if (x == ID) 1
                else if (x == HLO or x == TLO or x == nx(1)) 1
                else if (x > 10 and x % 10 == 2) STALE
                else 0 }]),
      clock: 1,
      procs: PIDS.mapBy(p => {
        pc: if (p < NE) (if (ITEMS > 0) "E1" else "done") else "D0",
        slot: 0, gen: 0, ref: 0, refv: 0, nxt: 0, nxtv: 0, tl: 0, tlv: 0, th: 0,
        al: 0, ah: 0, data: 0, sent: 0, tries: 0, vrNew: 0, vRel: 0, vrOld: 0, coh: LOCS.mapBy(x => 0),
      }),
      removed: [],
      emptySeen: false,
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
        s' = advance(s, p, k),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  // the queue as it stands in memory (latest values), following next
  // pointers from HEAD to a node that points to itself
  pure def chain(st: State): { members: Set[int], fin: bool, ok: bool, cur: int } =
    0.to(NN).fold(
      { members: Set(), fin: false, ok: true, cur: latest(st, HLO).v },
      (a, i) =>
        if (a.fin or not(a.ok)) a
        else if (bad(a.cur) or a.members.contains(a.cur)) { ...a, ok: false }
        else {
          val n = latest(st, nx(a.cur)).v
          val m = a.members.union(Set(a.cur))
          if (n == a.cur) { ...a, members: m, fin: true } else { ...a, members: m, cur: n }
        })

  val qChain = chain(s)
  val removedSet = s.removed.foldl(Set(), (acc, x) => acc.union(Set(x)))

  /// No dereference of something that is not a node; model bounds respected.
  val noFault = s.faults == Set()

  /// The list in memory is a proper chain and the head has not passed the tail.
  val listWellFormed = and {
    qChain.ok, qChain.fin, qChain.members.contains(latest(s, TLO).v),
  }

  /// A dequeuer never returns the contents a node had before it was
  /// (re)initialised for the item it now carries.
  val noStaleData = not(removedSet.contains(STALE))

  /// Only items actually added are removed, each at most once.
  val noDuplicates = and {
    s.removed.length() == size(removedSet),
    removedSet.subseteq(if (FREELIST) 1.to(NN) else ALL_ITEMS.union(Set(STALE))),
  }

  /// Once everything has stopped, every added item has been removed.
  /// (Not applicable with EXTRA tokens or in free list mode.)
  val noLoss = (quiescent and EXTRA == 0 and not(FREELIST)) implies and {
    removedSet == ALL_ITEMS,
    latest(s, SEM).v == 0,
  }

  /// Items from one enqueuer are removed in the order they were added.
  val fifoOrder = FREELIST or s.removed.indices().forall(i => s.removed.indices().forall(j =>
    (i < j and producerOf(s.removed[i]) == producerOf(s.removed[j]))
      implies s.removed[i] < s.removed[j]))

  /// A remove that got past the DEQ_SEM gate never reports an empty queue.
  /// (Not applicable with EXTRA tokens: empty is then a correct answer.)
  val noSpuriousEmpty = EXTRA > 0 or not(s.emptySeen)

  /// Everything that would corrupt the queue or lose, duplicate or reorder
  /// items.  noSpuriousEmpty is kept separate: it is a wrong answer from one
  /// call, not damage.
  val integrity = and {
    noFault, listWellFormed, noStaleData, noDuplicates, noLoss, fifoOrder,
  }

  val safety = and { integrity, noSpuriousEmpty }
}

// ---------------------------------------------------------------------------
// Configurations: ARMv8 with the atomics as written (ACQ_REL)
// ---------------------------------------------------------------------------

module wm_1e1d {
  import weak_mem(NE = 1, ND = 1, ITEMS = 2, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_2e1d {
  import weak_mem(NE = 2, ND = 1, ITEMS = 1, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_1e2d {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_2e2d {
  import weak_mem(NE = 2, ND = 2, ITEMS = 1, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

// ---------------------------------------------------------------------------
// Weaker variants, to see what the result depends on
// ---------------------------------------------------------------------------

// no ordering from address dependencies
module wm_1e1d_nodep {
  import weak_mem(NE = 1, ND = 1, ITEMS = 2, KMAX = 6, DEP = false, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_1e2d_nodep {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = false, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_2e2d_nodep {
  import weak_mem(NE = 2, ND = 2, ITEMS = 1, KMAX = 6, DEP = false, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

// atomics relaxed (atomic, but neither acquire nor release)
module wm_1e1d_relaxed {
  import weak_mem(NE = 1, ND = 1, ITEMS = 2, KMAX = 6, DEP = true, SYNC = false,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_1e2d_relaxed {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = true, SYNC = false,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_2e2d_relaxed {
  import weak_mem(NE = 2, ND = 2, ITEMS = 1, KMAX = 6, DEP = true, SYNC = false,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

// neither
module wm_1e2d_weakest {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = false, SYNC = false,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_2e2d_weakest {
  import weak_mem(NE = 2, ND = 2, ITEMS = 1, KMAX = 6, DEP = false, SYNC = false,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

// ---------------------------------------------------------------------------
// The code before the confirmed_empty fix: noSpuriousEmpty fails
// ---------------------------------------------------------------------------

module wm_1e2d_before {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = false, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

module wm_2e2d_before {
  import weak_mem(NE = 2, ND = 2, ITEMS = 1, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = false, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 9, FREELIST = false).*
}

// ---------------------------------------------------------------------------
// A list that is empty while a remover is allowed to try: the tail check in
// remove_front can pass on a stale TAIL
// ---------------------------------------------------------------------------

// one token more than items, as after shr_q_prod
module wm_prod {
  import weak_mem(NE = 1, ND = 2, ITEMS = 1, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 1, DTRIES = 2, FREELIST = false).*
}

module wm_prod2 {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 8, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 1, DTRIES = 2, FREELIST = false).*
}

// the free node list: one thread frees nodes, two allocate
module wm_free {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 2, FREELIST = true).*
}

// two threads free nodes, two allocate
module wm_free2 {
  import weak_mem(NE = 2, ND = 2, ITEMS = 1, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 2, FREELIST = true).*
}

// the code before both fixes: integrity fails
module wm_prod_before {
  import weak_mem(NE = 1, ND = 2, ITEMS = 1, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = false, FIX_TAIL = false,
                  EXTRA = 1, DTRIES = 2, FREELIST = false).*
}

module wm_free_before {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = false, FIX_TAIL = false,
                  EXTRA = 0, DTRIES = 2, FREELIST = true).*
}

// the self-pointer check alone is not enough: TAIL may lag one node behind,
// and a remover with an older TAIL can pop the node TAIL points at
module wm_free_selfonly {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = true, FIX_TAIL = false,
                  EXTRA = 0, DTRIES = 2, FREELIST = true).*
}

// the ordered TAIL read alone
module wm_free_tailonly {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 6, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = false, FIX_TAIL = true,
                  EXTRA = 0, DTRIES = 2, FREELIST = true).*
}

module wm_prod2_tailonly {
  import weak_mem(NE = 1, ND = 2, ITEMS = 2, KMAX = 8, DEP = true, SYNC = true,
                  FIX_EMPTY = true, FIX_SELF = false, FIX_TAIL = true,
                  EXTRA = 1, DTRIES = 2, FREELIST = false).*
}

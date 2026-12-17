// -*- mode: Bluespec; -*-
//
// The shared map's deferred release of retired indexes (src/shared_map.c)
// under ARM weak memory:
//
//   guard_map_memory     AFA( &hdr[ ACCESSORS ], 1 )
//   locate_bucket        ALOAD CURRENT_IDX, ALOAD PREV_IDX, the descriptor
//                        of each; if they differ, migrate a bucket of the
//                        previous index, then use the current one
//   grow_index           as above; if not growing, read TBL_NEXT of the
//                        current index, make an index and CAS it there if
//                        none, CAS CURRENT_IDX, then finish_growth
//   finish_growth        migrate every bucket of the old index, read its
//                        TBL_NEXT, CAS PREV_IDX past it; the thread whose CAS
//                        succeeds calls defer_index
//   defer_index          push on DEFER_HEAD: tp[ TBL_DEFER ] = head, CAS
//   unguard_map_memory   if DEFER_HEAD is empty, AFS ACCESSORS; otherwise
//                        release_deferred: take the whole list with a CAS,
//                        AFS ACCESSORS, and if the AFS returned 1 free every
//                        index on the list, else put each back
//
// The claim to check (the comment above defer_index): an index is freed
// only when no call that could reach it is in progress, because whether the
// ending call is alone is decided by the AFS itself, and a call that starts
// after that AFS is ordered after it and reads CURRENT_IDX and PREV_IDX as
// moved past the index.
//
// Memory is the view-based model of split_alloc_wm.qnt and extent_wm.qnt
// (Promising-ARM style, no promises): a plain load returns the last write at
// or before max( vrNew, coh[x], view of its address ), or any later one; an
// ALOAD also raises vrNew; CAS, AFA and AFS read the latest write and are
// acquire + release.  Header words, each index's descriptor (bucket count,
// tagged with the index's life so a read from an earlier life is seen),
// TBL_NEXT and TBL_DEFER are locations.  The allocator is sequentially
// consistent (split_alloc_wm.qnt checks it under weak memory) and gives the
// lowest free index id, so an index freed is soon reused.
//
// A call that reads or writes an index that has been freed, or freed and
// made again, since the call read the pointer to it is a fault: in the C it
// would read or DWCAS memory that is now another index, a pair, or free.
//
// Variants:
//   ALONE    "afs"    as the C: alone = ( AFS( ACCESSORS ) == 1 )
//            "load"   alone = ( ACCESSORS read with an ALOAD == 1 ), then AFS
//   EARLY    defer_index before the CAS on PREV_IDX (wrong under any model)
//   PLAIN    CURRENT_IDX, PREV_IDX and descriptors read with plain loads
//
module map_defer_wm {

  const CALLS: List[List[str]]   // per process: "get" or "grow" for each call
  const NI: int                  // index ids
  const KMAX: int
  const ALONE: str
  const EARLY: bool
  const PLAIN: bool

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    k: int,        // calls done
    kind: str,
    cur: int, curg: int, curv: int,      // CURRENT_IDX as read, its life, the view
    prev: int, prevg: int, prevv: int,   // PREV_IDX
    cnt: int, pcnt: int,                 // their bucket counts
    nx: int,                             // TBL_NEXT as read
    made: int,                           // index this call made
    ft: int, ftg: int, fcnt: int,        // finish_growth: index being retired
    dt: int, dnx: int, dret: str,        // defer_index: index, head as read, return pc
    tbl: int, tblv: int,                 // release_deferred: list walk
    alone: bool,
    vrNew: int,
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    live: int -> bool,      // index id allocated
    gen: int -> int,        // its life
    procs: int -> Proc,
    freed: int,             // ghost: indexes freed by release_deferred
    reused: int,            // ghost: indexes made again after being freed
    stale: int,
    faults: Set[str],
  }

  pure val NP = CALLS.length()
  pure val PIDS = 0.to(NP - 1)
  pure val IDS = 1.to(NI)
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val CUR = 1
  pure val PREV = 2
  pure val ACC = 3
  pure val DHEAD = 4
  pure def DESC(i: int): int = 10 + i
  pure def NEXT(i: int): int = 30 + i
  pure def DEF(i: int): int = 50 + i
  pure val NOLOC = -1
  pure val LOCS: Set[int] = Set(CUR, PREV, ACC, DHEAD)
    .union(IDS.map(i => Set(DESC(i), NEXT(i), DEF(i))).flatten())

  // a descriptor word: the life of the index and its bucket count
  pure def dval(g: int, c: int): int = g * 100 + c
  pure def dgen(v: int): int = v / 100
  pure def dcnt(v: int): int = v % 100

  pure val F_FREED = "a call used an index that was freed since it read the pointer"
  pure val F_OLD = "a descriptor was read from an earlier life of its index"
  pure val F_DOUBLE = "an index was freed twice"
  pure val F_BOUND = "model bound NI is too small"

  pure val IDLE: Proc = {
    pc: "G", k: 0, kind: "", cur: 0, curg: 0, curv: 0, prev: 0, prevg: 0, prevv: 0,
    cnt: 0, pcnt: 0, nx: 0, made: 0, ft: 0, ftg: 0, fcnt: 0, dt: 0, dnx: 0, dret: "",
    tbl: 0, tblv: 0, alone: false, vrNew: 0, coh: LOCS.mapBy(x => 0),
  }

  pure def flt(s: State, c: bool, m: str): State =
    if (c) { ...s, faults: s.faults.union(Set(m)) } else s
  pure def upd(s: State, p: int, m: Proc): State = { ...s, procs: s.procs.set(p, m) }

  // a call uses index i, whose pointer it read when the index was in life g
  pure def use(s: State, i: int, g: int): State =
    s.flt(i < 1 or i > NI or not(s.live.get(i)) or s.gen.get(i) != g, F_FREED)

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

  // a plain store
  pure def st(s: State, me: Proc, x: int, v: int): { s: State, me: Proc } =
    { s: { ...s, mem: s.mem.set(x, s.mem.get(x).append({ ts: s.clock, v: v })), clock: s.clock + 1 },
      me: { ...me, coh: me.coh.set(x, s.clock) } }

  // CAS / AFA / AFS: acquire + release
  pure def rmw(s: State, me: Proc, x: int, ok: bool, nv: int): { s: State, me: Proc, old: int } = {
    val a = latest(s, x)
    val me1 = { ...me, vrNew: max2(me.vrNew, a.ts), coh: me.coh.set(x, a.ts) }
    if (ok) {
      val w = st(s, me1, x, nv)
      { s: w.s, me: w.me, old: a.v }
    } else { s: s, me: me1, old: a.v }
  }

  pure def idxAcq: bool = not(PLAIN)

  // the location the next step loads, the view of its address, acquire
  pure def loadOf(s: State, p: int): (int, int, bool) = {
    val me = s.procs.get(p)
    val pc = me.pc
    if (pc == "L1") (CUR, 0, idxAcq)
    else if (pc == "L2") (PREV, 0, idxAcq)
    else if (pc == "L3") (if (me.cur >= 1 and me.cur <= NI) DESC(me.cur) else NOLOC, me.curv, idxAcq)
    else if (pc == "L4") (if (me.prev >= 1 and me.prev <= NI) DESC(me.prev) else NOLOC, me.prevv, idxAcq)
    else if (pc == "N1") (NEXT(me.cur), me.curv, true)
    else if (pc == "N4") (NEXT(me.cur), me.curv, true)
    else if (pc == "FG1") (NEXT(me.ft), 0, true)
    else if (pc == "D1") (DHEAD, 0, true)
    else if (pc == "U1") (DHEAD, 0, true)
    else if (pc == "R1") (DHEAD, 0, true)
    else if (pc == "RA") (ACC, 0, true)
    else if (pc == "R4") (if (me.tbl >= 1 and me.tbl <= NI) DEF(me.tbl) else NOLOC, me.tblv, false)
    else (NOLOC, 0, false)
  }

  pure def choices(s: State, p: int): int = {
    val l = loadOf(s, p)
    if (l._1 == NOLOC) 1 else cands(s, s.procs.get(p), l._1, l._2).length()
  }

  pure def canStep(s: State, p: int): bool = s.procs.get(p).pc != "end"

  pure def freeIndex(s: State, i: int): State =
    s.flt(not(s.live.get(i)), F_DOUBLE).with_live(i, false)

  pure def with_live(s: State, i: int, b: bool): State = { ...s, live: s.live.set(i, b) }

  pure def lowestFree(s: State): int =
    IDS.filter(i => not(s.live.get(i))).fold(NI + 1, (a, i) => min2(a, i))

  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val ld = loadOf(s, p)
    val isLoad = ld._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, ld._1, ld._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    val vw = max2(max2(ld._2, me0.vrNew), w.ts)
    val me = if (not(isLoad)) me0
             else if (ld._3) { ...me0, vrNew: vw, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)) }
             else { ...me0, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)) }
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    // ---- guard_map_memory ----
    if (pc == "G") {
      val r = rmw(s, me, ACC, true, now(s, ACC) + 1)
      r.s.upd(p, { ...r.me, kind: CALLS[p][me.k], pc: "L1" })
    }

    // ---- locate_bucket / grow_index: read the index pointers ----
    else if (pc == "L1")
      // the life of the index as it is now is the ghost of the pointer read
      s0.upd(p, { ...me, pc: "L2", cur: v, curg: if (v >= 1 and v <= NI) s.gen.get(v) else 0, curv: vw })
    else if (pc == "L2")
      s0.upd(p, { ...me, pc: "L3", prev: v, prevg: if (v >= 1 and v <= NI) s.gen.get(v) else 0, prevv: vw })
    else if (pc == "L3")
      // ct = reach( cur ); count = ALOAD( &ct[ TBL_COUNT ] )
      s0.use(me.cur, me.curg).flt(dgen(v) != me.curg, F_OLD)
        .upd(p, { ...me, cnt: dcnt(v), pc: if (me.prev != me.cur) "L4" else if (me.kind == "grow") "N1" else "B" })
    else if (pc == "L4")
      s0.use(me.prev, me.prevg).flt(dgen(v) != me.prevg, F_OLD)
        .upd(p, if (dcnt(v) > me.cnt) { ...me, pc: if (me.kind == "grow") "UG" else "L1" }   // stale read of cur
                else if (me.kind == "grow") { ...me, pc: "FG0", ft: me.prev, ftg: me.prevg, fcnt: dcnt(v) }
                else { ...me, pc: "M", pcnt: dcnt(v) })
    else if (pc == "M")
      // migrate_bucket on the previous index: DWCAS on its buckets
      s.use(me.prev, me.prevg).upd(p, { ...me, pc: "B" })
    else if (pc == "B")
      // bucket_at( cur ), then the operation on the bucket
      s.use(me.cur, me.curg).upd(p, { ...me, pc: "UG" })

    // ---- grow_index, not growing yet ----
    else if (pc == "N1")
      // next = ALOAD( &ct[ TBL_NEXT ] )
      s0.use(me.cur, me.curg)
        .upd(p, if (v != 0) { ...me, pc: "N5", nx: v } else { ...me, pc: "N2" })
    else if (pc == "N2") {
      // new_index( count * 2 ): allocate, write the descriptor, TBL_NEXT and
      // TBL_DEFER with plain stores
      val i = lowestFree(s)
      if (i > NI) s.flt(true, F_BOUND).upd(p, { ...me, pc: "UG" })
      else {
        val g = s.gen.get(i) + 1
        val a = st({ ...s, live: s.live.set(i, true), gen: s.gen.set(i, g),
                     reused: if (g > 1) s.reused + 1 else s.reused }, me, DESC(i), dval(g, me.cnt * 2))
        val b = st(a.s, a.me, NEXT(i), 0)
        val c = st(b.s, b.me, DEF(i), 0)
        c.s.upd(p, { ...c.me, pc: "N3", made: i })
      }
    }
    else if (pc == "N3") {
      // CAS( &ct[ TBL_NEXT ], &none, made ), else free_index( made )
      val r = rmw(s.use(me.cur, me.curg), me, NEXT(me.cur), now(s, NEXT(me.cur)) == 0, me.made)
      if (r.old == 0) r.s.upd(p, { ...r.me, pc: "N4" })
      else r.s.freeIndex(me.made).upd(p, { ...r.me, pc: "N4" })
    }
    else if (pc == "N4")
      s0.use(me.cur, me.curg).upd(p, { ...me, pc: "N5", nx: v })
    else if (pc == "N5") {
      // CAS( &hdr[ CURRENT_IDX ], &cur, next ), then finish_growth( cur )
      val r = rmw(s, me, CUR, now(s, CUR) == me.cur, me.nx)
      r.s.upd(p, { ...r.me, pc: "FG0", ft: me.cur, ftg: me.curg, fcnt: me.cnt })
    }

    // ---- finish_growth( ft ) ----
    else if (pc == "FG0")
      // migrate_bucket for every bucket
      s.use(me.ft, me.ftg).upd(p, { ...me, pc: if (EARLY) "FE" else "FG1" })
    else if (pc == "FE") {
      // variant: defer_index before the CAS on PREV_IDX
      s.upd(p, { ...me, pc: "D1", dt: me.ft, dret: "FG1" })
    }
    else if (pc == "FG1")
      s0.use(me.ft, me.ftg).upd(p, { ...me, pc: "FG2", nx: v })
    else if (pc == "FG2") {
      val r = rmw(s, me, PREV, now(s, PREV) == me.ft, me.nx)
      if (r.old == me.ft and not(EARLY)) r.s.upd(p, { ...r.me, pc: "D1", dt: me.ft, dret: "UG" })
      else r.s.upd(p, { ...r.me, pc: "UG" })
    }

    // ---- defer_index( dt ) ----
    else if (pc == "D1")
      s0.upd(p, { ...me, pc: "D2", dnx: v })
    else if (pc == "D2") {
      // tp[ TBL_DEFER ] = next
      val a = st(s, me, DEF(me.dt), me.dnx)
      a.s.upd(p, { ...a.me, pc: "D3" })
    }
    else if (pc == "D3") {
      val r = rmw(s, me, DHEAD, now(s, DHEAD) == me.dnx, me.dt)
      if (r.old == me.dnx) r.s.upd(p, { ...r.me, pc: me.dret })
      else r.s.upd(p, { ...r.me, pc: "D2", dnx: r.old })
    }

    // ---- unguard_map_memory ----
    else if (pc == "UG")
      s.upd(p, { ...me, pc: "U1" })
    else if (pc == "U1")
      // if ( ALOAD( &hdr[ DEFER_HEAD ] ) == 0 ) AFS, else release_deferred
      s0.upd(p, { ...me, pc: if (v == 0) "UA" else "R1" })
    else if (pc == "UA") {
      val r = rmw(s, me, ACC, true, now(s, ACC) - 1)
      r.s.upd(p, { ...r.me, pc: "END" })
    }

    // ---- release_deferred ----
    else if (pc == "R1")
      s0.upd(p, { ...me, pc: "R2", tbl: v, tblv: vw })
    else if (pc == "R2")
      if (me.tbl == 0) s.upd(p, { ...me, pc: if (ALONE == "load") "RA" else "R3" })
      else {
        val r = rmw(s, me, DHEAD, now(s, DHEAD) == me.tbl, 0)
        if (r.old == me.tbl) r.s.upd(p, { ...r.me, pc: if (ALONE == "load") "RA" else "R3" })
        else r.s.upd(p, { ...r.me, tbl: r.old, tblv: r.me.vrNew })
      }
    else if (pc == "RA")
      // variant: alone = ( ALOAD( &hdr[ ACCESSORS ] ) == 1 )
      s0.upd(p, { ...me, pc: "R3", alone: v == 1 })
    else if (pc == "R3") {
      // alone = ( AFS( &hdr[ ACCESSORS ], 1 ) == 1 )
      val r = rmw(s, me, ACC, true, now(s, ACC) - 1)
      r.s.upd(p, { ...r.me, pc: "R4", alone: if (ALONE == "load") me.alone else r.old == 1 })
    }
    else if (pc == "R4")
      // while ( tbl != 0 ): next = tp[ TBL_DEFER ]; free or defer; tbl = next
      if (me.tbl == 0) s.upd(p, { ...me, pc: "END" })
      else if (me.alone)
        { ...s0.freeIndex(me.tbl), freed: s.freed + 1 }.upd(p, { ...me, tbl: v, tblv: vw })
      else s0.upd(p, { ...me, pc: "D1", dt: me.tbl, dret: "R4", tbl: v, tblv: vw })

    else if (pc == "END") {
      val n = me.k + 1
      s.upd(p, { ...IDLE, k: n, vrNew: me.vrNew, coh: me.coh,
                 pc: if (n == CALLS[p].length()) "end" else "G" })
    }
    else s
  }

  // ---- state reduction (as in split_alloc_wm.qnt) ----

  pure def floorOf(s: State, x: int): int = {
    val live = PIDS.filter(p => s.procs.get(p).pc != "end")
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
        { ...m, vrNew: r(m.vrNew), curv: r(m.curv), prevv: r(m.prevv), tblv: r(m.tblv),
                coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  // ====================== state machine ======================

  var s: State

  pure def initVal(x: int): int =
    if (x == CUR or x == PREV) 1
    else if (x == DESC(1)) dval(1, 1)
    else 0

  action init = {
    s' = {
      mem: LOCS.mapBy(x => [{ ts: 0, v: initVal(x) }]),
      clock: 1,
      live: IDS.mapBy(i => i == 1),
      gen: IDS.mapBy(i => if (i == 1) 1 else 0),
      procs: PIDS.mapBy(p => IDLE),
      freed: 0,
      reused: 0,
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
        val nx = advance(s, p, k)
        s' = canon(if (k < choices(s, p) - 1) { ...nx, stale: 1 } else nx),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  val noFault = s.faults == Set()

  /// CURRENT_IDX and PREV_IDX name live indexes.
  val pointersLive = s.live.get(now(s, CUR)) and s.live.get(now(s, PREV))

  /// ACCESSORS is the number of calls between guard and their AFS.
  val accessorsExact = now(s, ACC) == PIDS.filter(p => {
    val m = s.procs.get(p)
    if (Set("G", "END", "end", "R4").contains(m.pc)) false
    else if (Set("D1", "D2", "D3").contains(m.pc)) m.dret != "R4"
    else true
  }).size()

  val safety = and { noFault, pointersLive, accessorsExact }

  // witnesses, expected to be VIOLATED
  val neverFreed = s.freed == 0
  val neverReused = s.reused == 0
  val neverStale = s.stale == 0
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// a grower that grows twice (the second reuses the first index once it is
// freed) against a process that gets twice
module mdw_grow_get {
  import map_defer_wm(CALLS = [["grow", "grow"], ["get", "get"]], NI = 3, KMAX = 8,
                      ALONE = "afs", EARLY = false, PLAIN = false).*
}

// two growers racing, one get
module mdw_grow_grow {
  import map_defer_wm(CALLS = [["grow", "get"], ["grow", "get"]], NI = 3, KMAX = 8,
                      ALONE = "afs", EARLY = false, PLAIN = false).*
}

// three processes
module mdw_3 {
  import map_defer_wm(CALLS = [["grow", "grow"], ["get"], ["get"]], NI = 3, KMAX = 8,
                      ALONE = "afs", EARLY = false, PLAIN = false).*
}

// plain loads of the index pointers and descriptors
module mdw_grow_get_plain {
  import map_defer_wm(CALLS = [["grow", "grow"], ["get", "get"]], NI = 3, KMAX = 8,
                      ALONE = "afs", EARLY = false, PLAIN = true).*
}

// ---- variants, expected to FAIL ----

// alone decided by a separate load of ACCESSORS
module mdw_grow_get_load {
  import map_defer_wm(CALLS = [["grow", "grow"], ["get", "get"]], NI = 3, KMAX = 8,
                      ALONE = "load", EARLY = false, PLAIN = false).*
}

// defer_index before PREV_IDX has moved past the index: every thread in
// finish_growth defers it, not only the one whose CAS moves PREV_IDX (with
// one grower the index is never freed early: the grower's own call holds
// ACCESSORS up until PREV_IDX has moved)
module mdw_grow_grow_early {
  import map_defer_wm(CALLS = [["grow", "get"], ["grow", "get"]], NI = 3, KMAX = 8,
                      ALONE = "afs", EARLY = true, PLAIN = false).*
}

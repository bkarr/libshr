// -*- mode: Bluespec; -*-
//
// extent.qnt under ARM weak memory: growth of the shared memory object and
// each handle's extent list (src/shared_int.c), as the code is now:
//
//   expand                grow the file (posix_fallocate), then CAS
//                         EXPAND_SIZE, then CAS SIZE up to it
//   resize_extent         if extent->slots != SIZE, mmap a new extent of
//                         SIZE slots, CAS tail->next, CAS base->current
//   insure_in_range       loop resize_extent until the slot fits
//   insure_fit            loop expand until a slot range fits
//   alloc_new_data        CAS on DATA_ALLOC, bounded by SIZE
//   release_prev_extents  munmap superseded extents while accessors <= 1
//   guard / unguard       AFA / AFS on accessors around every call
//
// Read extent.qnt first: the steps, workload and properties are its, with
// the growth policy fixed to what the code does (the file grown before
// EXPAND_SIZE, by the pages needed, no size limit).
//
// Memory.  Words in the file (SIZE, EXPAND_SIZE, DATA_ALLOC, and PUB, the
// word through which a writer hands a slot to readers) and words of a
// handle shared by its threads (base->current, base->prev, accessors,
// releasing, and each extent's next) follow the view-based model of
// weak_mem.qnt and split_alloc_wm.qnt (Promising-ARM style, no promises):
//
//   - a plain load of x may return the last write to x at or before
//     max( vrNew, coh[x], view of its address ), or any later one
//   - an acquire load (ALOAD) also raises vrNew to what it read
//   - CAS, AFA and AFS read the latest write and are acquire + release: the
//     read raises vrNew; a later load may still be older than the RMW's own
//     write, as on ARM (no store-to-load order without a full fence)
//   - ORDER_READS() (a full fence, DMB ISH on ARM) raises vrNew to the
//     newest write the thread has seen or made
//
// Every word of the file is read through some extent's array, so its load
// has an address dependency on the load of that extent's pointer (the view
// of that load bounds it); DATA_ALLOC is given none, which allows more.
//
// The kernel and malloc are sequentially consistent: the file length, which
// extents are mapped, and extent_s records (an extent's slot count is set
// before the CAS that links it and never changes, so with the address
// dependency every thread that has the pointer reads it right).
//
// Options for the C (false/false/false/false is the code as it is now):
//
//   CUR_ACQ      every read of base->current is an ALOAD
//   GUARD_FENCE  ORDER_READS() after the AFA in guard, before the call reads
//                base->current
//   REL_FENCE    ORDER_READS() in release_prev_extents after each read of
//                base->current, before it reads accessors and head->next
//   PUB_ACQ      a reader loads the published slot index with acquire (the
//                queue and the map follow links they read with ALOAD or CAS)
//
// Abstractions, beyond those of extent.qnt: one size of request (PG slots),
// no MAX_SIZE; no promises, load buffering or compiler reordering; a load
// chooses among at most KMAX + 1 writes.
//
module extent_wm {

  const WRITERS: List[int]   // handle used by each writer thread
  const READERS: List[int]   // handle used by each reader thread
  const NH: int              // number of handles
  const WOPS: int            // allocations per writer thread
  const WOPS2: int           // allocations by the second writer thread, if any
  const ROPS: int            // accesses per reader thread
  const S0: int              // initial SIZE
  const PG: int              // slots added per expansion
  const MAXFILE: int         // largest file posix_fallocate will allow
  const MAXEXT: int          // model bound on extents per handle
  const KMAX: int
  const CUR_ACQ: bool
  const GUARD_FENCE: bool
  const REL_FENCE: bool
  const PUB_ACQ: bool

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    ret: str,     // caller of resize_extent: "F" (insure_fit) or "I" (insure_in_range)
    ve: int,      // view.extent
    vev: int,     // the view its pointer was read at
    ext: int,     // the extent argument of expand / resize_extent
    extv: int,
    cur: int,     // resize_extent: base->current as read on entry (tail)
    curv: int,
    nw: int,      // resize_extent: extent just created
    nx: int,      // a ->next pointer that was read
    nxv: int,     // the view it was read at
    na: int,      // node_alloc
    target: int,  // expand: EXPAND_SIZE as read
    want: int,    // expand: size this call grows to
    prev: int,    // expand: SIZE as read
    sprev: int,   // expand: expected value of the SIZE CAS
    slot: int,    // reader: slot index being accessed
    hold: int,    // extent whose array the call keeps using
    holdv: int,
    head: int,    // release_prev_extents: extent being released
    headv: int,   // the view its pointer was read at
    done: int,
    vrNew: int,
    coh: int -> int,
  }

  type Ext = { slots: int, st: int }   // st: 0 unused, 1 mapped, 2 unmapped and freed

  type State = {
    mem: int -> List[Write],
    clock: int,
    file: int,
    exts: (int, int) -> Ext,
    nextId: int -> int,     // per handle: the next extent id malloc gives
    procs: int -> Proc,
    nomem: int,             // calls that ended in SH_ERR_NOMEM
    stale: int,             // ghost: 1 once a load returned an older write
    faults: Set[str],
  }

  pure val NW = WRITERS.length()
  pure val NR = READERS.length()
  pure val PIDS = 0.to(NW + NR - 1)
  pure val HANDLES = 0.to(NH - 1)
  pure val EIDS = 1.to(MAXEXT)

  pure def isWriter(p: int): bool = p < NW
  pure def hOf(p: int): int = if (p < NW) WRITERS[p] else READERS[p - NW]
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  // locations
  pure val SIZE = 1
  pure val EXPAND = 2
  pure val DALLOC = 3
  pure val PUB = 4
  pure def CUR(h: int): int = 10 + 10 * h
  pure def PREV(h: int): int = 11 + 10 * h
  pure def ACC(h: int): int = 12 + 10 * h
  pure def REL(h: int): int = 13 + 10 * h
  pure def NEXT(h: int, e: int): int = 100 + 20 * h + e
  pure val NOLOC = -1
  pure val LOCS: Set[int] =
    Set(SIZE, EXPAND, DALLOC, PUB)
      .union(HANDLES.map(h => Set(CUR(h), PREV(h), ACC(h), REL(h))).flatten())
      .union(HANDLES.map(h => EIDS.map(e => NEXT(h, e))).flatten())

  pure val F_FREED = "use of an extent_s after release_prev_extents freed it"
  pure val F_UNMAPPED = "access through an extent that has been unmapped"
  pure val F_RANGE = "access to a slot beyond the end of the mapped extent"
  pure val F_EOF = "access to a mapped slot beyond end of file (SIGBUS)"
  pure val F_SPURIOUS = "a published slot was reported out of range (SH_ERR_NOMEM)"
  pure val F_NULL = "base->prev or an extent pointer became NULL"

  pure val IDLE: Proc = {
    pc: "", ret: "", ve: 0, vev: 0, ext: 0, extv: 0, cur: 0, curv: 0, nw: 0, nx: 0, nxv: 0, na: 0, target: 0,
    want: 0, prev: 0, sprev: 0, slot: 0, hold: 0, holdv: 0, head: 0, headv: 0, done: 0,
    vrNew: 0, coh: LOCS.mapBy(x => 0),
  }

  pure val NOEXT: Ext = { slots: 0, st: 0 }

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s
  pure def upd(s: State, p: int, m: Proc): State = { ...s, procs: s.procs.set(p, m) }
  pure def ex(s: State, h: int, e: int): Ext =
    if (e < 1 or e > MAXEXT) NOEXT else s.exts.get((h, e))
  pure def slotsOf(s: State, h: int, e: int): int = ex(s, h, e).slots

  pure def deref(s: State, h: int, e: int): State =
    s.flt(e == 0, F_NULL).flt(e != 0 and ex(s, h, e).st != 1, F_FREED)

  pure def touch(s: State, h: int, e: int, slot: int): State =
    s.flt(e == 0, F_NULL)
     .flt(e != 0 and ex(s, h, e).st != 1, F_UNMAPPED)
     .flt(ex(s, h, e).st == 1 and slot >= ex(s, h, e).slots, F_RANGE)
     .flt(ex(s, h, e).st == 1 and slot < ex(s, h, e).slots and slot >= s.file, F_EOF)

  // ---- memory ----

  pure def latest(s: State, x: int): Write = {
    val h = s.mem.get(x)
    h[h.length() - 1]
  }
  pure def now(s: State, x: int): int = latest(s, x).v

  pure def wr(s: State, x: int, v: int, ts: int): State =
    { ...s, mem: s.mem.set(x, s.mem.get(x).append({ ts: ts, v: v })) }

  pure def cands(s: State, me: Proc, x: int, va: int): List[Write] = {
    val h = s.mem.get(x)
    val bound = max2(max2(va, me.vrNew), me.coh.get(x))
    val start = h.indices().filter(i => h[i].ts <= bound)
                 .fold(0, (a, i) => if (i > a) i else a)
    h.slice(start, h.length())
  }

  // the newest write this thread has seen or made
  pure def seen(me: Proc): int = LOCS.fold(me.vrNew, (a, x) => max2(a, me.coh.get(x)))

  // ORDER_READS(): a full fence
  pure def fence(me: Proc): Proc = { ...me, vrNew: seen(me) }

  // an atomic read-modify-write of x: f gives the new value from the old,
  // or none (a failed CAS); acquire + release
  pure def rmw(s: State, me: Proc, x: int, ok: bool, nv: int): { s: State, me: Proc, old: int } = {
    val a = latest(s, x)
    val me1 = { ...me, vrNew: max2(me.vrNew, a.ts), coh: me.coh.set(x, a.ts) }
    if (ok)
      { s: { ...wr(s, x, nv, s.clock), clock: s.clock + 1 },
        me: { ...me1, coh: me1.coh.set(x, s.clock) }, old: a.v }
    else { s: s, me: me1, old: a.v }
  }

  // the location the next step loads, the view of its address, and whether
  // the load is an acquire; NOLOC if the step loads nothing
  pure def loadOf(s: State, p: int): (int, int, bool) = {
    val me = s.procs.get(p)
    val h = hOf(p)
    val pc = me.pc
    if (Set("F0", "F2", "X1", "Z1", "Z7", "C0", "L1").contains(pc)) (CUR(h), 0, CUR_ACQ)
    // insure_in_range reads base->current once, on its first pass
    else if (pc == "I1" and me.ve == 0) (CUR(h), 0, CUR_ACQ)
    // words of the file are read through some extent's array: the load's
    // address depends on the load of that extent's pointer
    else if (Set("X2", "X3", "X5", "X6").contains(pc)) (SIZE, me.extv, false)
    else if (Set("Z2", "Z3").contains(pc)) (SIZE, me.curv, false)
    else if (pc == "N2") (SIZE, me.vev, false)
    else if (pc == "N1") (DALLOC, 0, false)
    else if (pc == "X4") (EXPAND, me.extv, false)
    else if (pc == "C1") (PUB, me.holdv, PUB_ACQ)
    else if (pc == "L0b") (PREV(h), 0, false)
    else if (pc == "L2") (ACC(h), 0, false)
    else if (pc == "L3") (if (me.head == 0) NOLOC else NEXT(h, me.head), me.headv, false)
    else (NOLOC, 0, false)
  }

  pure def choices(s: State, p: int): int = {
    val l = loadOf(s, p)
    if (l._1 == NOLOC) 1 else cands(s, s.procs.get(p), l._1, l._2).length()
  }

  pure def canStep(s: State, p: int): bool = s.procs.get(p).pc != "done"

  pure def rzReturn(me: Proc, e: int, ev: int): Proc =
    { ...me, ve: e, vev: ev, pc: if (me.ret == "F") "F1" else "I1" }

  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val h = hOf(p)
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

    // ---- guard: AFA( &accessors, 1 ) ----
    if (pc == "G") {
      val r = rmw(s, me, ACC(h), true, now(s, ACC(h)) + 1)
      val m = if (GUARD_FENCE) fence(r.me) else r.me
      r.s.upd(p, { ...m, pc: if (isWriter(p)) "N1" else "C0" })
    }

    // ================= alloc_new_data =================
    else if (pc == "N1")
      s0.upd(p, { ...me, pc: "F0", na: v })
    // ---- insure_fit ----
    else if (pc == "F0")
      s0.upd(p, { ...me, pc: "F1", ve: v, vev: vw })
    else if (pc == "F1")
      s.deref(h, me.ve)
        .upd(p, if (me.na + 1 >= slotsOf(s, h, me.ve)) { ...me, pc: "X1", ext: me.ve, extv: me.vev }
                else { ...me, pc: "F2" })
    else if (pc == "F2")
      s0.upd(p, { ...me, pc: "N2", ve: v, vev: vw })
    else if (pc == "N2")
      // while ( alloc_end < array[ SIZE ] )
      if (me.na + 1 < v) s0.touch(h, me.ve, 0).upd(p, { ...me, pc: "N3" })
      else { ...s0, nomem: s0.nomem + 1 }.touch(h, me.ve, 0).upd(p, { ...me, pc: "L0" })
    else if (pc == "N3") {
      val r = rmw(s, me, DALLOC, now(s, DALLOC) == me.na, me.na + 1)
      if (r.old == me.na) r.s.touch(h, me.ve, 0).upd(p, { ...r.me, pc: "N4" })
      else r.s.touch(h, me.ve, 0).upd(p, { ...r.me, pc: "N1" })
    }
    else if (pc == "N4") {
      // array[ node_alloc ] = slots, then the slot is linked (a releasing CAS)
      val r = rmw(s.touch(h, me.ve, me.na), me, PUB, true, me.na)
      r.s.upd(p, { ...r.me, pc: "L0" })
    }

    // ================= expand( extent ) =================
    else if (pc == "X1")
      if (me.ext != v) s0.upd(p, { ...me, pc: "F1", ve: v, vev: vw })
      else s0.upd(p, { ...me, pc: "X2" })
    else if (pc == "X2")
      s0.touch(h, me.ext, 0)
        .upd(p, if (slotsOf(s, h, me.ext) != v) { ...me, pc: "Z1", ret: "F" }
                else { ...me, pc: "X3" })
    else if (pc == "X3")
      s0.touch(h, me.ext, 0).upd(p, { ...me, pc: "XA", prev: v, want: slotsOf(s, h, me.ext) + PG })
    else if (pc == "XA")
      // grow_file( size ): posix_fallocate, grow only
      if (me.want <= MAXFILE)
        { ...s, file: max2(s.file, me.want) }.upd(p, { ...me, pc: "XC" })
      else
        { ...s, nomem: s.nomem + 1 }.upd(p, { ...me, pc: "L0" })
    else if (pc == "XC") {
      // if ( size > prev ) CAS( &array[ EXPAND_SIZE ], &prev, size )
      if (me.want > me.prev) {
        val r = rmw(s, me, EXPAND, now(s, EXPAND) == me.prev, me.want)
        r.s.touch(h, me.ext, 0).upd(p, { ...r.me, pc: "X4" })
      } else s.touch(h, me.ext, 0).upd(p, { ...me, pc: "X4" })
    }
    else if (pc == "X4")
      s0.touch(h, me.ext, 0).upd(p, { ...me, pc: "X5", target: v })
    else if (pc == "X5")
      s0.touch(h, me.ext, 0).upd(p, { ...me, pc: "X5b", sprev: v })
    else if (pc == "X5b")
      if (me.sprev >= me.target) s.upd(p, { ...me, pc: "X6" })
      else {
        val r = rmw(s, me, SIZE, now(s, SIZE) == me.sprev, me.target)
        if (r.old == me.sprev) r.s.touch(h, me.ext, 0).upd(p, { ...r.me, pc: "X6" })
        else r.s.touch(h, me.ext, 0).upd(p, { ...r.me, sprev: r.old })
      }
    else if (pc == "X6")
      s0.touch(h, me.ext, 0)
        .upd(p, if (slotsOf(s, h, me.ext) != v) { ...me, pc: "Z1", ret: "F" }
                else { ...me, pc: "F1", ve: me.ext, vev: me.extv })

    // ================= resize_extent( extent ) =================
    else if (pc == "Z1")
      if (me.ext != v) s0.upd(p, rzReturn(me, v, vw))
      else s0.upd(p, { ...me, pc: "Z2", cur: v, curv: vw })
    else if (pc == "Z2")
      s0.touch(h, me.cur, 0)
        .upd(p, if (slotsOf(s, h, me.ext) == v) rzReturn(me, me.cur, me.curv) else { ...me, pc: "Z3" })
    else if (pc == "Z3") {
      // create_extent( &next, array[ SIZE ], ... ): calloc, set slots, mmap
      val id = s.nextId.get(h)
      s0.flt(id > MAXEXT, "model bound MAXEXT is too small")
        .touch(h, me.cur, 0)
        .flt(v > s.file, F_EOF)
        .upd(p, { ...me, pc: "Z4", nw: id })
        .with_ext(h, id, { slots: v, st: 1 })
    }
    else if (pc == "Z4") {
      // CAS( &tail->next, &expected_next, next )
      val r = rmw(s.deref(h, me.cur), me, NEXT(h, me.cur), now(s, NEXT(h, me.cur)) == 0, me.nw)
      if (r.old == 0) r.s.upd(p, { ...r.me, pc: "Z5a" })
      else r.s.upd(p, { ...r.me, pc: "Z5c", nx: r.old })
    }
    else if (pc == "Z5a") {
      // CAS( &base->current, &tail, next )
      val r = rmw(s, me, CUR(h), now(s, CUR(h)) == me.cur, me.nw)
      r.s.upd(p, { ...r.me, pc: "Z7" })
    }
    else if (pc == "Z5c") {
      // CAS( &base->current, &tail, tail->next ); the failed CAS above read
      // tail->next as the latest write, which the C reads again
      val r = rmw(s, me, CUR(h), now(s, CUR(h)) == me.cur, me.nx)
      r.s.upd(p, { ...r.me, pc: "Z6" })
    }
    else if (pc == "Z6")
      // munmap( next->array, next->size ); free( next )
      s.with_ext(h, me.nw, { ...ex(s, h, me.nw), st: 2 }).upd(p, { ...me, pc: "Z7" })
    else if (pc == "Z7")
      s0.upd(p, rzReturn(me, v, vw))

    // ================= reader: follow a published slot =================
    else if (pc == "C0")
      // long *array = q->current->array, kept for the rest of the call
      s0.upd(p, { ...me, pc: "C1", hold: v, holdv: vw })
    else if (pc == "C1")
      // a slot index read from shared memory; 0 = nothing published yet
      if (v == 0) s0.touch(h, me.hold, 0).upd(p, { ...me, pc: "C3" })
      else s0.touch(h, me.hold, 0).upd(p, { ...me, pc: "I1", slot: v, ve: 0, ext: 0 })
    // ---- insure_in_range( slot ) ----
    else if (pc == "I1") {
      // current = base->current (first pass), or the extent resize returned
      val c = if (me.ve == 0) v else me.ve
      val cv = if (me.ve == 0) vw else me.vev
      if (me.ve != 0 and me.ve == me.ext)
        // resize_extent returned the extent it was given: slot "not valid"
        s.flt(true, F_SPURIOUS).upd(p, { ...me, pc: "C3" })
      else if (me.slot < slotsOf(s, h, c)) s0.deref(h, c).upd(p, { ...me, pc: "C2", ve: c, vev: cv })
      else s0.deref(h, c).upd(p, { ...me, pc: "Z1", ret: "I", ext: c, extv: cv })
    }
    else if (pc == "C2")
      s.touch(h, me.ve, me.slot).upd(p, { ...me, pc: "C3" })
    else if (pc == "C3")
      s.touch(h, me.hold, 0).upd(p, { ...me, pc: "L0" })

    // ================= release_prev_extents =================
    else if (pc == "L0") {
      // if ( !CAS( &base->releasing, &idle, 1 ) ) return
      val r = rmw(s, me, REL(h), now(s, REL(h)) == 0, 1)
      if (r.old == 0) r.s.upd(p, { ...r.me, pc: "L0b" })
      else r.s.upd(p, { ...r.me, pc: "UG" })
    }
    else if (pc == "L0b")
      // extent_s *head = base->prev
      s0.upd(p, { ...me, pc: "L1", head: v, headv: vw })
    else if (pc == "L1") {
      // while ( head != base->current )
      val m = if (REL_FENCE) fence(me) else me
      s0.upd(p, { ...m, pc: if (me.head == v) "LX" else "L2" })
    }
    else if (pc == "L2")
      // if ( base->accessors > 1 ) break
      s0.upd(p, { ...me, pc: if (v > 1) "LX" else "L3" })
    else if (pc == "L3")
      // extent_s *next = head->next
      s0.deref(h, me.head).upd(p, { ...me, pc: "L4", nx: v, nxv: vw })
    else if (pc == "L4") {
      // if ( !CAS( &base->prev, &head, next ) ) break
      val r = rmw(s, me, PREV(h), now(s, PREV(h)) == me.head, me.nx)
      if (r.old == me.head) r.s.flt(me.nx == 0, F_NULL).upd(p, { ...r.me, pc: "L5" })
      else r.s.upd(p, { ...r.me, pc: "LX" })
    }
    else if (pc == "L5")
      // munmap( head->array, head->size ); free( head ); head = next
      s.with_ext(h, me.head, { ...ex(s, h, me.head), st: 2 })
        .upd(p, { ...me, pc: if (me.nx == 0) "LX" else "L1", head: me.nx, headv: me.nxv })
    else if (pc == "LX") {
      // CAS( &base->releasing, &busy, 0 )
      val r = rmw(s, me, REL(h), now(s, REL(h)) == 1, 0)
      r.s.upd(p, { ...r.me, pc: "UG" })
    }

    else if (pc == "UG") {
      // unguard: AFS( &accessors, 1 )
      val r = rmw(s, me, ACC(h), true, now(s, ACC(h)) - 1)
      val n = me.done + 1
      r.s.upd(p, { ...IDLE, done: n, vrNew: r.me.vrNew, coh: r.me.coh,
                   pc: if (n == (if (p == 1 and NW > 1) WOPS2 else if (isWriter(p)) WOPS else ROPS)) "done" else "G" })
    }
    else s
  }

  pure def with_ext(s: State, h: int, e: int, x: Ext): State =
    if (e < 1 or e > MAXEXT) s else { ...s, exts: s.exts.set((h, e), x),
      nextId: if (x.st == 1 and s.nextId.get(h) == e) s.nextId.set(h, e + 1) else s.nextId }

  // ---- state reduction (as in split_alloc_wm.qnt) ----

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
        { ...m, vrNew: r(m.vrNew), headv: r(m.headv), nxv: r(m.nxv),
                vev: r(m.vev), extv: r(m.extv), curv: r(m.curv), holdv: r(m.holdv),
                coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  // ====================== state machine ======================

  var s: State

  pure def initVal(x: int): int =
    if (x == SIZE or x == EXPAND) S0
    else if (x == DALLOC) 1
    else if (HANDLES.exists(h => x == CUR(h) or x == PREV(h))) 1
    else 0

  action init = {
    s' = {
      mem: LOCS.mapBy(x => [{ ts: 0, v: initVal(x) }]),
      clock: 1,
      file: S0,
      exts: tuples(HANDLES, EIDS).mapBy(t => if (t._2 == 1) { slots: S0, st: 1 } else NOEXT),
      nextId: HANDLES.mapBy(h => 2),
      procs: PIDS.mapBy(p => { ...IDLE, pc: "G" }),
      nomem: 0,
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

  /// SIZE never exceeds the file, EXPAND_SIZE never trails SIZE, nothing is
  /// allocated beyond SIZE.
  val sizesConsistent = and {
    now(s, SIZE) <= s.file,
    now(s, SIZE) <= now(s, EXPAND),
    now(s, DALLOC) <= now(s, SIZE),
  }

  /// No extent is mapped longer than the file.
  val mappedWithinFile = HANDLES.forall(h => EIDS.forall(e =>
    ex(s, h, e).st == 1 implies ex(s, h, e).slots <= s.file))

  /// Each handle's extent list runs from prev to current through mapped
  /// extents of strictly increasing length.
  val extentListOk = HANDLES.forall(h => {
    val w = EIDS.fold({ cur: now(s, PREV(h)), ok: true, fin: false }, (a, i) =>
      if (a.fin or not(a.ok)) a
      else if (a.cur == 0 or ex(s, h, a.cur).st != 1) { ...a, ok: false }
      else if (a.cur == now(s, CUR(h))) { ...a, fin: true }
      else {
        val n = now(s, NEXT(h, a.cur))
        if (n == 0 or slotsOf(s, h, n) <= slotsOf(s, h, a.cur)) { ...a, ok: false }
        else { ...a, cur: n } })
    w.ok and w.fin
  })

  val safety = and { noFault, sizesConsistent, mappedWithinFile, extentListOk }

  // Witnesses, expected to be VIOLATED
  val neverStale = s.stale == 0
  val neverGrown = now(s, SIZE) == S0
}

// ---------------------------------------------------------------------------
// Configurations.  CUR_ACQ, GUARD_FENCE, REL_FENCE and PUB_ACQ all false is
// the code as it is now.
// ---------------------------------------------------------------------------

// a writer grows the object while a reader thread shares its handle
module ewm_wr_now {
  import extent_wm(WRITERS = [0], READERS = [0], NH = 1, WOPS = 2, WOPS2 = 2, ROPS = 1,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 4, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = false, REL_FENCE = false, PUB_ACQ = false).*
}

// two writer threads sharing a handle
module ewm_2thread_now {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 2, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = false, REL_FENCE = false, PUB_ACQ = false).*
}

// a writer in one process, a reader in another
module ewm_xproc_now {
  import extent_wm(WRITERS = [0], READERS = [1], NH = 2, WOPS = 2, WOPS2 = 2, ROPS = 1,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 4, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = false, REL_FENCE = false, PUB_ACQ = false).*
}

// ---- with ORDER_READS() after the guard's AFA and in the releaser ----

module ewm_wr_fix {
  import extent_wm(WRITERS = [0], READERS = [0], NH = 1, WOPS = 2, WOPS2 = 2, ROPS = 1,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 4, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = true, REL_FENCE = true, PUB_ACQ = false).*
}

module ewm_2thread_fix {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 2, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = true, REL_FENCE = true, PUB_ACQ = false).*
}

module ewm_xproc_fix {
  import extent_wm(WRITERS = [0], READERS = [1], NH = 2, WOPS = 2, WOPS2 = 2, ROPS = 1,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 4, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = true, REL_FENCE = true, PUB_ACQ = false).*
}

// ---- one fence only: expected to FAIL ----

module ewm_2thread_guard_only {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 2, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = true, REL_FENCE = false, PUB_ACQ = false).*
}

module ewm_2thread_rel_only {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 2, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = false, REL_FENCE = true, PUB_ACQ = false).*
}

// ---- the second writer allocates once (ewm_2thread_fix ran past 37.9M
// states, depth 81, with 3.45M still queued, without ending) ----

module ewm_2thread_small_now {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 1, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = false, REL_FENCE = false, PUB_ACQ = false).*
}

module ewm_2thread_small_guard_only {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 1, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = true, REL_FENCE = false, PUB_ACQ = false).*
}

module ewm_2thread_small_rel_only {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 1, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = false, REL_FENCE = true, PUB_ACQ = false).*
}

module ewm_2thread_small_fix {
  import extent_wm(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, WOPS2 = 1, ROPS = 0,
                   S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5, KMAX = 6,
                   CUR_ACQ = false, GUARD_FENCE = true, REL_FENCE = true, PUB_ACQ = false).*
}

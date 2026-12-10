// -*- mode: Bluespec; -*-
//
// Quint model of libshr shared memory growth (src/shared_int.c):
//
//   expand                grow the backing file and publish array[ SIZE ]
//   resize_extent         map a new extent for this handle, append it to the
//                         handle's extent list and advance base->current
//   insure_in_range       make a slot index addressable before using it
//   insure_fit            loop on expand until a slot range fits
//   alloc_new_data        CAS on DATA_ALLOC, bounded by array[ SIZE ]
//   release_prev_extents  munmap superseded extents when accessors <= 1
//   guard_q_memory / unguard_q_memory
//
// Two kinds of state:
//
//   shared between all processes (lives in the mapped file):
//       array[ SIZE ], array[ EXPAND_SIZE ], array[ DATA_ALLOC ], file size
//   private to one handle (shr_q_s), shared by the threads using it:
//       base->current, base->prev, base->accessors, the extent_s list
//
// A "handle" is one shr_q_open / shr_q_create result.  Separate processes
// have separate handles; threads in one process may share a handle.
//
// Granularity: every read or write of shared-file state or of handle state
// is one atomic step.
//
// Workload: writer threads allocate one slot at a time (growing the file
// when needed) and publish the slot index; reader threads pick up any
// published slot index and access it, the way the queue code follows a
// node or data slot reference written by another process.
//
// Abstractions:
//
//   - sizes are in slots; a "page" is PG slots, and each allocation is 1 slot
//   - mmap / munmap are modelled as an extent being live or dead; touching a
//     dead extent, or a slot at or past an extent's length, is a fault
//   - posix_fallocate fails (SH_ERR_NOMEM) once the file would exceed MAXFILE
//   - steps are sequentially consistent
//
module extent {

  const WRITERS: List[int]   // handle used by each writer thread
  const READERS: List[int]   // handle used by each reader thread
  const NH: int              // number of handles
  const WOPS: int            // allocations per writer thread
  const ROPS: int            // accesses per reader thread
  const S0: int              // initial array[ SIZE ]
  const PG: int              // slots added per expansion
  const MAXFILE: int         // largest file size posix_fallocate will allow
  const MAXEXT: int          // model bound on extents created per handle

  // ---- growth policy of expand ----
  //
  // All zero / false / empty: expand as it is in src/shared_int.c, growing
  // by exactly the pages the request needs.
  //
  // GROW_DIV:    0, or grow by the larger of the pages needed and
  //              (current size / GROW_DIV)  -- geometric growth
  // MAXSIZE:     array[ MAX_SIZE ], the size limit of the object; 0 for none
  // CLAMP:       a geometric step that would pass MAXSIZE is cut back to
  //              MAXSIZE, as long as the pages needed still fit
  // FALLBACK:    if posix_fallocate fails for a geometric step, try again
  //              with just the pages needed
  // ALLOC_FIRST: the file is grown to the size this call computed before
  //              that size is put in EXPAND_SIZE, so EXPAND_SIZE never names
  //              a size the file does not have
  // NEEDS:       pages needed per expansion by each writer thread (empty:
  //              PG for all of them)
  const GROW_DIV: int
  const MAXSIZE: int
  const CLAMP: bool
  const FALLBACK: bool
  const ALLOC_FIRST: bool
  const NEEDS: List[int]

  // Both true: the model follows src/shared_int.c as it is now.
  // Set one to false to get the code as it was before that fix, which
  // reproduces the defect the fix removes.
  //
  // FIX_RANGE:   insure_in_range loops, re-checking the slot against the
  //              extent resize_extent returned, until the slot fits.
  // FIX_RELEASE: release_prev_extents is entered by one thread at a time per
  //              handle (base->releasing, taken with CAS before base->prev is
  //              read and cleared on every exit path).
  const FIX_RANGE: bool
  const FIX_RELEASE: bool

  type Extent = { slots: int, next: int, st: int }  // st: 0 unused, 1 mapped, 2 unmapped+freed
  type Handle = { current: int, prev: int, accessors: int, nextId: int, releasing: bool }

  type Proc = {
    pc: str,
    ret: str,     // caller of resize_extent: "F" (insure_fit) or "I" (insure_in_range)
    ve: int,      // view.extent
    ext: int,     // the extent argument of expand / resize_extent
    cur: int,     // resize_extent: base->current as read on entry (also "tail")
    nw: int,      // resize_extent: extent just created
    nx: int,      // a ->next pointer that was read
    na: int,      // node_alloc
    target: int,  // expand: captured EXPAND_SIZE
    want: int,    // expand: size this call computed
    minw: int,    // expand: smallest size that satisfies the request
    prev: int,    // expand: array[ SIZE ] as read
    sprev: int,   // expand: expected value for the SIZE CAS
    slot: int,    // reader: slot index being accessed
    hold: int,    // extent whose array pointer the operation keeps using
    head: int,    // release_prev_extents: extent being released
    done: int,
  }

  type State = {
    size: int,              // array[ SIZE ]
    expand: int,            // array[ EXPAND_SIZE ]
    file: int,              // length of the backing file
    dalloc: int,            // array[ DATA_ALLOC ]
    published: Set[int],    // slot indices other threads may follow
    handles: int -> Handle,
    exts: (int, int) -> Extent,
    procs: int -> Proc,
    nomem: int,             // operations that ended in SH_ERR_NOMEM
    early: int,             // ... while growth by the pages needed was still possible
    faults: Set[str],       // kinds of memory-safety violation seen so far
  }

  pure val NW = WRITERS.length()
  pure val NR = READERS.length()
  pure val PIDS = 0.to(NW + NR - 1)
  pure val HANDLES = 0.to(NH - 1)
  pure val SLOTS = 1.to(MAXFILE)

  pure def isWriter(p: int): bool = p < NW
  pure def hOf(p: int): int = if (p < NW) WRITERS[p] else READERS[p - NW]

  pure val IDLE: Proc = {
    pc: "", ret: "", ve: 0, ext: 0, cur: 0, nw: 0, nx: 0, na: 0, target: 0, want: 0, minw: 0,
    prev: 0, sprev: 0, slot: 0, hold: 0, head: 0, done: 0,
  }

  pure val F_FREED = "use of an extent_s after release_prev_extents freed it"
  pure val F_UNMAPPED = "access through an extent that has been unmapped"
  pure val F_RANGE = "access to a slot beyond the end of the mapped extent"
  pure val F_EOF = "access to a mapped slot beyond end of file (SIGBUS)"

  pure val NOEXT: Extent = { slots: 0, next: 0, st: 0 }

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def ex(s: State, h: int, e: int): Extent =
    if (e < 1 or e > MAXEXT) NOEXT else s.exts.get((h, e))

  // dereference of an extent_s (->slots, ->next, ->array)
  pure def deref(s: State, h: int, e: int): State =
    s.flt(ex(s, h, e).st != 1, F_FREED)

  // access to array[ slot ] through extent e of handle h
  pure def touch(s: State, h: int, e: int, slot: int): State =
    s.flt(ex(s, h, e).st != 1, F_UNMAPPED)
     .flt(ex(s, h, e).st == 1 and slot >= ex(s, h, e).slots,
          F_RANGE)
     .flt(ex(s, h, e).st == 1 and slot < ex(s, h, e).slots and slot >= s.file,
          F_EOF)

  pure def setH(s: State, h: int, v: Handle): State =
    { ...s, handles: s.handles.set(h, v) }

  pure def setE(s: State, h: int, e: int, v: Extent): State =
    { ...s, exts: s.exts.set((h, e), v) }

  // pages needed per expansion by thread p
  pure def pgOf(p: int): int = if (NEEDS.length() == 0) PG else NEEDS[p]

  // the size expand asks for when the extent has cur slots and needs pg more
  pure def growTo(cur: int, pg: int): int = {
    val geo = if (GROW_DIV > 0 and cur / GROW_DIV > pg) cur + cur / GROW_DIV else cur + pg
    if (CLAMP and MAXSIZE != 0 and geo > MAXSIZE and cur + pg <= MAXSIZE) MAXSIZE else geo
  }

  // SH_ERR_NOMEM from expand; counted as early if the true size plus the
  // pages needed is within both limits
  pure def failNomem(s: State, pg: int): State =
    { ...s, nomem: s.nomem + 1,
      early: if (s.size + pg <= MAXFILE and (MAXSIZE == 0 or s.size + pg <= MAXSIZE))
               s.early + 1 else s.early }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    and { pc != "done", pc == "C1" implies s.published != Set() }
  }

  // where release_prev_extents goes when it returns
  pure val REL_EXIT = if (FIX_RELEASE) "LX" else "UG"

  // resize_extent returned, with the result in view.extent
  pure def rzReturn(me: Proc, e: int): Proc =
    { ...me, ve: e, pc: if (me.ret == "F") "F1" else if (FIX_RANGE) "I1" else "C2" }

  // one atomic step of thread p; b is the published slot a reader picks
  pure def advance(s: State, p: int, b: int): State = {
    val me = s.procs.get(p)
    val pc = me.pc
    val h = hOf(p)
    val H = s.handles.get(h)

    if (pc == "G")
      // guard_q_memory: AFA( &q->accessors, 1 )
      s.setH(h, { ...H, accessors: H.accessors + 1 })
        .upd(p, { ...me, pc: if (isWriter(p)) "N1" else "C0" })

    // ================= alloc_new_data =================
    else if (pc == "N1")
      // node_alloc = array[ DATA_ALLOC ]
      s.upd(p, { ...me, pc: "F0", na: s.dalloc })

    // ---- insure_fit ----
    else if (pc == "F0")
      // view.extent = base->current
      s.upd(p, { ...me, pc: "F1", ve: H.current })
    else if (pc == "F1")
      // while ( end >= view.extent->slots ) view = expand( base, view.extent, slots )
      s.deref(h, me.ve)
        .upd(p, if (me.na + 1 >= ex(s, h, me.ve).slots) { ...me, pc: "X1", ext: me.ve }
                else { ...me, pc: "F2" })
    else if (pc == "F2")
      // view.extent = base->current; return
      s.upd(p, { ...me, pc: "N2", ve: H.current })

    else if (pc == "N2")
      // while ( view.status == SH_OK && alloc_end < array[ SIZE ] )
      if (me.na + 1 < s.size) s.touch(h, me.ve, 0).upd(p, { ...me, pc: "N3" })
      else { ...s, nomem: s.nomem + 1 }.touch(h, me.ve, 0).upd(p, { ...me, pc: "L0" })
    else if (pc == "N3")
      // CAS( &array[ DATA_ALLOC ], &node_alloc, alloc_end )
      if (s.dalloc == me.na)
        { ...s, dalloc: me.na + 1 }.touch(h, me.ve, 0).upd(p, { ...me, pc: "N4" })
      else
        s.touch(h, me.ve, 0).upd(p, { ...me, pc: "N1" })
    else if (pc == "N4")
      // array[ node_alloc ] = slots; the slot is then linked where others find it
      { ...s, published: s.published.union(Set(me.na)) }
        .touch(h, me.ve, me.na)
        .upd(p, { ...me, pc: "L0" })

    // ================= expand( extent ) =================
    else if (pc == "X1")
      // if ( extent != base->current ) return view with base->current
      if (me.ext != H.current) s.upd(p, { ...me, pc: "F1", ve: H.current })
      else s.upd(p, { ...me, pc: "X2" })
    else if (pc == "X2")
      // if ( extent->slots != array[ SIZE ] ) return resize_extent( base, extent )
      s.touch(h, me.ext, 0)
        .upd(p, if (ex(s, h, me.ext).slots != s.size) { ...me, pc: "Z1", ret: "F" }
                else { ...me, pc: "X3" })
    else if (pc == "X3")
      // long prev = array[ SIZE ] << SZ_SHIFT
      s.touch(h, me.ext, 0).upd(p, { ...me, pc: "X3b", prev: s.size })
    else if (pc == "X3b")
      // long size = calculate_realloc_size( extent, slots )
      // if ( array[ MAX_SIZE ] != 0 && size > array[ MAX_SIZE ] ) return SH_ERR_NOMEM
      val cur = ex(s, h, me.ext).slots
      val want = growTo(cur, pgOf(p))
      if (MAXSIZE != 0 and want > MAXSIZE)
        s.failNomem(pgOf(p)).touch(h, me.ext, 0).upd(p, { ...me, pc: "L0" })
      else
        s.touch(h, me.ext, 0)
          .upd(p, { ...me, pc: if (ALLOC_FIRST) "XA" else "XC", want: want, minw: cur + pgOf(p) })
    else if (pc == "XA")
      // (ALLOC_FIRST) posix_fallocate( base->fd, 0, size ) -- grow only
      if (me.want <= MAXFILE)
        { ...s, file: if (me.want > s.file) me.want else s.file }.upd(p, { ...me, pc: "XC" })
      else if (FALLBACK and me.minw < me.want)
        // size = the pages needed; try again
        s.upd(p, { ...me, want: me.minw })
      else
        s.failNomem(pgOf(p)).upd(p, { ...me, pc: "L0" })
    else if (pc == "XC")
      // if ( size > prev ) CAS( &array[ EXPAND_SIZE ], &prev, size )
      val s2 = if (me.want > me.prev and s.expand == me.prev) { ...s, expand: me.want } else s
      s2.touch(h, me.ext, 0).upd(p, { ...me, pc: "X4" })
    else if (pc == "X4")
      // long target = array[ EXPAND_SIZE ]
      s.touch(h, me.ext, 0)
        .upd(p, { ...me, pc: if (ALLOC_FIRST) "X5" else "X4b", target: s.expand })
    else if (pc == "X4b")
      // posix_fallocate( base->fd, 0, target ) -- grow only
      if (me.target <= MAXFILE)
        { ...s, file: if (me.target > s.file) me.target else s.file }
          .upd(p, { ...me, pc: "X5" })
      else if (FALLBACK and me.minw < me.target and me.minw <= MAXFILE)
        // posix_fallocate( base->fd, 0, the pages needed ); target = that
        { ...s, file: if (me.minw > s.file) me.minw else s.file }
          .upd(p, { ...me, pc: "X5", target: me.minw })
      else
        s.failNomem(pgOf(p)).upd(p, { ...me, pc: "L0" })
    else if (pc == "X5")
      // long sprev = array[ SIZE ]
      s.touch(h, me.ext, 0).upd(p, { ...me, pc: "X5b", sprev: s.size })
    else if (pc == "X5b")
      // while ( sprev < tslots ) if ( CAS( &array[ SIZE ], &sprev, tslots ) ) break
      if (me.sprev >= me.target) s.upd(p, { ...me, pc: "X6" })
      else if (s.size == me.sprev)
        { ...s, size: me.target }.touch(h, me.ext, 0).upd(p, { ...me, pc: "X6" })
      else
        s.touch(h, me.ext, 0).upd(p, { ...me, sprev: s.size })
    else if (pc == "X6")
      // if ( extent->slots != array[ SIZE ] ) view = resize_extent( base, extent )
      s.touch(h, me.ext, 0)
        .upd(p, if (ex(s, h, me.ext).slots != s.size) { ...me, pc: "Z1", ret: "F" }
                else { ...me, pc: "F1", ve: me.ext })

    // ================= resize_extent( extent ) =================
    else if (pc == "Z1")
      // view.extent = base->current; if ( extent != view.extent ) return view
      if (me.ext != H.current) s.upd(p, rzReturn(me, H.current))
      else s.upd(p, { ...me, pc: "Z2", cur: H.current })
    else if (pc == "Z2")
      // if ( extent->slots == array[ SIZE ] ) return view
      s.touch(h, me.cur, 0)
        .upd(p, if (ex(s, h, me.ext).slots == s.size) rzReturn(me, me.cur)
                else { ...me, pc: "Z3" })
    else if (pc == "Z3")
      // create_extent( &next, array[ SIZE ], ... ) -- calloc + mmap
      s.flt(H.nextId > MAXEXT, "model bound MAXEXT is too small")
        .touch(h, me.cur, 0)
        .setE(h, H.nextId, { slots: s.size, next: 0, st: 1 })
        .setH(h, { ...H, nextId: H.nextId + 1 })
        .upd(p, { ...me, pc: "Z4", nw: H.nextId })
    else if (pc == "Z4")
      // CAS( &tail->next, &expected_next, next )
      if (ex(s, h, me.cur).next == 0)
        s.deref(h, me.cur)
          .setE(h, me.cur, { ...ex(s, h, me.cur), next: me.nw })
          .upd(p, { ...me, pc: "Z5a" })
      else
        s.deref(h, me.cur).upd(p, { ...me, pc: "Z5b" })
    else if (pc == "Z5a")
      // CAS( &base->current, &tail, next )
      val s2 = if (H.current == me.cur) s.setH(h, { ...H, current: me.nw }) else s
      s2.upd(p, { ...me, pc: "Z7" })
    else if (pc == "Z5b")
      // read tail->next for the CAS below
      s.deref(h, me.cur).upd(p, { ...me, pc: "Z5c", nx: ex(s, h, me.cur).next })
    else if (pc == "Z5c")
      // CAS( &base->current, &tail, tail->next )
      val s2 = if (H.current == me.cur) s.setH(h, { ...H, current: me.nx }) else s
      s2.upd(p, { ...me, pc: "Z6" })
    else if (pc == "Z6")
      // munmap( next->array, next->size ); free( next )
      s.setE(h, me.nw, { ...ex(s, h, me.nw), st: 2 }).upd(p, { ...me, pc: "Z7" })
    else if (pc == "Z7")
      // view.extent = base->current; return view
      s.upd(p, rzReturn(me, H.current))

    // ================= reader: follow a published slot =================
    else if (pc == "C0")
      // long *array = q->current->array -- kept for the rest of the operation
      s.upd(p, { ...me, pc: "C1", hold: H.current })
    else if (pc == "C1")
      // a slot index read from shared memory
      s.touch(h, me.hold, 0).upd(p, { ...me, pc: "I1", slot: b })
    // ---- insure_in_range( slot ) ----
    else if (pc == "I1")
      // if ( slot < base->current->slots ) return view with base->current
      if (me.slot < ex(s, h, H.current).slots) s.upd(p, { ...me, pc: "C2", ve: H.current })
      else s.upd(p, { ...me, pc: "I2" })
    else if (pc == "I2")
      // view = resize_extent( base, base->current ); view.slot = slot
      s.upd(p, { ...me, pc: "Z1", ret: "I", ext: H.current })
    else if (pc == "C2")
      // array = view.extent->array; ... array[ slot ]
      s.touch(h, me.ve, me.slot).upd(p, { ...me, pc: "C3" })
    else if (pc == "C3")
      // later header access through the array pointer taken at the start
      s.touch(h, me.hold, 0).upd(p, { ...me, pc: "L0" })

    // ================= release_prev_extents =================
    else if (pc == "L0")
      if (FIX_RELEASE and H.releasing)
        // if ( !CAS( &base->releasing, &idle, 1 ) ) return
        s.upd(p, { ...me, pc: "UG" })
      else
        // (flag taken;) extent_s *head = base->prev
        s.setH(h, { ...H, releasing: FIX_RELEASE }).upd(p, { ...me, pc: "L1", head: H.prev })
    else if (pc == "L1")
      // while ( head != base->current )
      s.upd(p, { ...me, pc: if (me.head == H.current) REL_EXIT else "L2" })
    else if (pc == "L2")
      // if ( base->accessors > 1 ) return
      s.upd(p, { ...me, pc: if (H.accessors > 1) REL_EXIT else "L3" })
    else if (pc == "LX")
      // CAS( &base->releasing, &busy, 0 )
      s.setH(h, { ...H, releasing: false }).upd(p, { ...me, pc: "UG" })
    else if (pc == "L3")
      // extent_s *next = head->next
      s.deref(h, me.head).upd(p, { ...me, pc: "L4", nx: ex(s, h, me.head).next })
    else if (pc == "L4")
      // if ( !CAS( &base->prev, &head, next ) ) return
      if (H.prev == me.head)
        s.setH(h, { ...H, prev: me.nx }).upd(p, { ...me, pc: "L5" })
      else
        s.upd(p, { ...me, pc: REL_EXIT })
    else if (pc == "L5")
      // munmap( head->array, head->size ); free( head ); head = next
      s.setE(h, me.head, { ...ex(s, h, me.head), st: 2 })
        .upd(p, { ...me, pc: "L1", head: me.nx })

    else if (pc == "UG")
      // unguard_q_memory: AFS( &q->accessors, 1 )
      val n = me.done + 1
      s.setH(h, { ...H, accessors: H.accessors - 1 })
        .upd(p, { ...IDLE, done: n,
                  pc: if (n == (if (isWriter(p)) WOPS else ROPS)) "done" else "G" })

    else s
  }

  // ====================== state machine ======================

  var s: State

  action init = {
    s' = {
      size: S0,
      expand: S0,
      file: S0,
      dalloc: 1,
      published: Set(),
      handles: HANDLES.mapBy(h => { current: 1, prev: 1, accessors: 0, nextId: 2, releasing: false }),
      exts: tuples(HANDLES, 1.to(MAXEXT)).mapBy(t =>
        if (t._2 == 1) { slots: S0, next: 0, st: 1 } else NOEXT),
      procs: PIDS.mapBy(p => { ...IDLE, pc: "G" }),
      nomem: 0,
      early: 0,
      faults: Set(),
    }
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet b = oneOf(SLOTS)
      all {
        canStep(s, p),
        if (s.procs.get(p).pc == "C1") s.published.contains(b) else b == 1,
        s' = advance(s, p, b),
      }
    },
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  /// No memory-safety violation of any kind.
  val noFault = s.faults == Set()

  /// release_prev_extents never reads an extent_s another thread has freed.
  val noUseAfterFree = not(s.faults.contains(F_FREED))

  /// No access through an array pointer whose extent has been munmap'ed.
  val noUnmappedAccess = not(s.faults.contains(F_UNMAPPED))

  /// Every slot access is inside the extent it goes through.
  val noOutOfRange = not(s.faults.contains(F_RANGE))

  /// No access to a mapped page that lies beyond end of file.
  val noSigbus = not(s.faults.contains(F_EOF))

  /// SIZE never exceeds the real file size, EXPAND_SIZE never trails SIZE,
  /// and nothing is allocated beyond SIZE.
  val sizesConsistent = and {
    s.size <= s.file,
    s.size <= s.expand,
    s.dalloc <= s.size,
    s.published.forall(k => k < s.size),
  }

  /// No extent is ever mapped longer than the file.
  val mappedWithinFile = HANDLES.forall(h => 1.to(MAXEXT).forall(e =>
    ex(s, h, e).st == 1 implies ex(s, h, e).slots <= s.file))

  /// Each handle's extent list runs from prev to current through mapped
  /// extents of strictly increasing length.
  val extentListOk = HANDLES.forall(h => {
    val H = s.handles.get(h)
    val w = 1.to(MAXEXT).fold({ cur: H.prev, ok: true, fin: false }, (a, i) =>
      if (a.fin or not(a.ok)) a
      else if (ex(s, h, a.cur).st != 1) { ...a, ok: false }
      else if (a.cur == H.current) { ...a, fin: true }
      else if (ex(s, h, ex(s, h, a.cur).next).slots <= ex(s, h, a.cur).slots) { ...a, ok: false }
      else { ...a, cur: ex(s, h, a.cur).next })
    w.ok and w.fin
  })

  /// The accessor count matches the threads actually inside a guarded call.
  val accessorsExact = HANDLES.forall(h =>
    s.handles.get(h).accessors ==
      size(PIDS.filter(p => hOf(p) == h and s.procs.get(p).pc != "G"
                            and s.procs.get(p).pc != "done")))

  /// The file was large enough that nothing failed with SH_ERR_NOMEM.
  val noNomem = s.nomem == 0

  /// SH_ERR_NOMEM is returned only when the pages needed no longer fit.
  val noEarlyNomem = s.early == 0

  /// EXPAND_SIZE names a size the file has, except while a call is between
  /// setting EXPAND_SIZE and growing the file.  If this fails, a failed
  /// posix_fallocate has left EXPAND_SIZE ahead of the file for good.
  val expandBacked = or {
    s.expand <= s.file,
    PIDS.exists(p => Set("X4", "X4b").contains(s.procs.get(p).pc)),
  }

  /// With ALLOC_FIRST, EXPAND_SIZE never names a size the file lacks.
  val expandWithinFile = s.expand <= s.file

  /// Witness (expected to fail): the object never reaches its limit.
  val neverAtLimit = s.size < (if (MAXSIZE != 0 and MAXSIZE < MAXFILE) MAXSIZE else MAXFILE)

  val growthSafety = and {
    noFault, sizesConsistent, mappedWithinFile, extentListOk, accessorsExact,
    noEarlyNomem, expandBacked,
  }

  val safety = and {
    noFault, sizesConsistent, mappedWithinFile, extentListOk, accessorsExact,
  }
}

// ---------------------------------------------------------------------------
// Configurations.  Each has a *_before twin with both fixes switched off.
// ---------------------------------------------------------------------------

// two processes (one handle each) growing the same queue
module ext_2proc {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 2, ROPS = 0,
                S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// one process writes and grows; in another process two reader threads share
// a handle
module ext_writer_reader {
  import extent(WRITERS = [0], READERS = [1, 1], NH = 2, WOPS = 3, ROPS = 2,
                S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// two threads sharing one handle, both growing the queue
module ext_2thread {
  import extent(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, ROPS = 0,
                S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// one process grows the queue; in a second process a writer thread and a
// reader thread share a handle (large: not exhaustible in 45 minutes)
module ext_shared_handle {
  import extent(WRITERS = [0, 1], READERS = [1], NH = 2, WOPS = 4, ROPS = 1,
                S0 = 3, PG = 1, MAXFILE = 7, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// growth hits the file size limit: SH_ERR_NOMEM
module ext_nomem {
  import extent(WRITERS = [0, 1], READERS = [1], NH = 2, WOPS = 3, ROPS = 1,
                S0 = 3, PG = 1, MAXFILE = 4, MAXEXT = 4,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// ---- the code before the fixes ----

// fails noUseAfterFree
module ext_2thread_before {
  import extent(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 2, ROPS = 0,
                S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 6,
                FIX_RANGE = false, FIX_RELEASE = false,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// fails noUseAfterFree
module ext_writer_reader_before {
  import extent(WRITERS = [0], READERS = [1, 1], NH = 2, WOPS = 3, ROPS = 2,
                S0 = 3, PG = 1, MAXFILE = 6, MAXEXT = 5,
                FIX_RANGE = false, FIX_RELEASE = false,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// fails noUseAfterFree
module ext_nomem_before {
  import extent(WRITERS = [0, 1], READERS = [1], NH = 2, WOPS = 3, ROPS = 1,
                S0 = 3, PG = 1, MAXFILE = 4, MAXEXT = 4,
                FIX_RANGE = false, FIX_RELEASE = false,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// fails noOutOfRange (counterexample at depth 118) and noUseAfterFree
module ext_shared_handle_before {
  import extent(WRITERS = [0, 1], READERS = [1], NH = 2, WOPS = 4, ROPS = 1,
                S0 = 3, PG = 1, MAXFILE = 7, MAXEXT = 6,
                FIX_RANGE = false, FIX_RELEASE = false,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// ---------------------------------------------------------------------------
// Geometric growth of expand.  GROW_DIV = 2 grows by half the current size
// (the code would use a smaller fraction; the model needs the step to exceed
// one page at these sizes).  Check with --invariant growthSafety.
//
// geo_*      the proposed expand: geometric step, cut back at MAX_SIZE, file
//            grown before EXPAND_SIZE is set, retry with the pages needed
// The others each leave one part out, or keep the present order of steps.
// ---------------------------------------------------------------------------

// two processes growing the same object, no limit reached
module geo_2proc {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 3, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 13, MAXEXT = 5,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// two threads sharing a handle
module geo_2thread {
  import extent(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 3, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 13, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// one process grows; two reader threads share a handle in another
module geo_writer_reader {
  import extent(WRITERS = [0], READERS = [1, 1], NH = 2, WOPS = 4, ROPS = 2,
                S0 = 4, PG = 1, MAXFILE = 13, MAXEXT = 5,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// size limit that a geometric step would pass (4 -> 6 -> 9 > 7)
module geo_limit {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 20, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 7, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// posix_fallocate fails for the geometric step but not for the pages needed
module geo_file {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 7, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// the same with two threads sharing a handle
module geo_file_thread {
  import extent(WRITERS = [0, 0], READERS = [], NH = 1, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 7, MAXEXT = 7,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// writers that need different numbers of pages, file limit reached
module geo_needs {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 3, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 8, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = [1, 2]).*
}

// size limit, with a reader thread sharing a handle with a writer
module geo_limit_reader {
  import extent(WRITERS = [0, 1], READERS = [1], NH = 2, WOPS = 3, ROPS = 1,
                S0 = 4, PG = 1, MAXFILE = 20, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 7, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// ---- variants that are expected to fail ----

// fails noEarlyNomem: the geometric step passes MAX_SIZE and is refused
module geo_no_clamp {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 20, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 7, CLAMP = false, FALLBACK = true,
                ALLOC_FIRST = true, NEEDS = []).*
}

// fails noEarlyNomem: posix_fallocate refuses the geometric step
module geo_no_fallback {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 7, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = false,
                ALLOC_FIRST = true, NEEDS = []).*
}

// present order of steps (EXPAND_SIZE set, then the file grown), no retry
module geo_old_order {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 7, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

// present order of steps with the retry added
module geo_old_order_fallback {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 7, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = false, NEEDS = []).*
}

// present order with the retry, writers needing different page counts
module geo_old_order_needs {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 3, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 8, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 2, MAXSIZE = 0, CLAMP = true, FALLBACK = true,
                ALLOC_FIRST = false, NEEDS = [1, 2]).*
}

// ---- expand as it is now, for comparison ----

// present expand, writers needing different page counts, file limit reached
module now_needs {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 3, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 6, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 0, MAXSIZE = 0, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = [1, 2]).*
}

// present expand with a size limit
module now_limit {
  import extent(WRITERS = [0, 1], READERS = [], NH = 2, WOPS = 4, ROPS = 0,
                S0 = 4, PG = 1, MAXFILE = 20, MAXEXT = 6,
                FIX_RANGE = true, FIX_RELEASE = true,
                GROW_DIV = 0, MAXSIZE = 7, CLAMP = false, FALLBACK = false,
                ALLOC_FIRST = false, NEEDS = []).*
}

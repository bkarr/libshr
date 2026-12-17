// -*- mode: Bluespec; -*-
//
// Change notification and the exact change feed of the shared map
// (src/shared_map.c) under ARM weak memory.
//
// Writer, one call per "put":
//   guard_map_memory     AFA( &hdr[ ACCESSORS ], 1 )
//   copy_kv_pair         token = AFA( &hdr[ ID_CNTR ], 1 )
//   publish / replace    DWCAS on the entry word (here one word per writer,
//                        holding the token of the value it names)
//   note_change          old = AFA( &hdr[ CHANGES ], 2 ); if old has the
//                        asleep bit: AFAND( CHANGES, ~1 ), futex wake all
//   unguard_map_memory   x = ALOAD( &hdr[ ID_CNTR ] );
//                        alone = ( AFS( &hdr[ ACCESSORS ], 1 ) == 1 );
//                        if alone, raise MARK to x with a CAS loop
//
// Reader, the loop documented for shr_map_wait:
//   seen = shr_map_changes     ALOAD CHANGES
//   m    = shr_map_mark        ALOAD MARK
//   shr_map_scan( after T )    a guarded call that ALOADs every entry word
//                              and returns those with token >= T
//   T = m
//   shr_map_wait( seen )       w = ALOAD CHANGES; if its count differs from
//                              seen, go round again; else CAS w -> w | 1 and
//                              futex wait on w | 1 (the kernel compares and
//                              sleeps atomically); woken, start the wait again
//
// The claims to check:
//   noLostWake  a reader is never asleep while the count differs from the
//               one it waits on
//   noMiss      at quiescence, with the reader asleep, the value each entry
//               holds was returned by one of its scans: no change is missed,
//               however the writes and the reader's steps interleave
//
// MARK is what makes noMiss hold: a writer draws its token before it
// publishes, so ID_CNTR read by the reader may already count a token whose
// entry is published only after the reader's scan has passed it.  MARK is
// raised only by a call that ends alone, to the ID_CNTR it read before its
// AFS, so every token below MARK belongs to a call that has ended.
//
// Memory is the view-based model of map_defer_wm.qnt (Promising-ARM style,
// no promises): a load returns the last write at or before max( vrNew,
// coh[x], view of its address ), or any later one; an ALOAD also raises
// vrNew; CAS, AFA, AFS and the futex compare read the latest write and are
// acquire + release.
//
// Variants:
//   NOTE_FIRST  the writer bumps CHANGES before it publishes
//   WEAK        false: sequential consistency, for variants that fail without
//               weak memory, whose counterexamples are then found quickly
//   MARK        "safe"   as the C
//               "idc"    the reader uses ALOAD( ID_CNTR ) as its mark
//               "late"   the ending call reads ID_CNTR after its AFS
//
module map_notify_wm {

  const CALLS: List[List[str]]   // per process: "put", or "feed" (the reader, one per model)
  const KMAX: int
  const NOTE_FIRST: bool
  const MARK: str
  const WEAK: bool               // false: every load reads the latest write (sequential consistency)

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    k: int,        // calls done
    kind: str,
    t: int,        // token drawn
    x: int,        // ID_CNTR read at the end of a call
    alone: bool,
    ret: str,      // where the end of a guarded call returns to
    // reader
    seen: int,     // CHANGES as read, without the asleep bit
    m: int,        // mark read
    tt: int,       // after token of this scan
    si: int,       // entry being read
    w: int,        // CHANGES as read by the wait
    vrNew: int,
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    procs: int -> Proc,
    returned: Set[int],     // ghost: tokens returned by the reader's scans
    raised: bool,           // ghost: MARK was raised
    slept: bool,            // ghost: the reader went to sleep
    woken: bool,            // ghost: a writer woke a sleeper
    stale: int,
    faults: Set[str],
  }

  pure val NP = CALLS.length()
  pure val PIDS = 0.to(NP - 1)
  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def min2(a: int, b: int): int = if (a < b) a else b

  pure val ACC = 1
  pure val IDC = 2
  pure val MRK = 3
  pure val CHG = 4
  pure def ENT(p: int): int = 10 + p
  pure val NOLOC = -1
  pure val WRITERS = PIDS.filter(p => CALLS[p].indices().exists(i => CALLS[p][i] == "put"))
  pure val LOCS: Set[int] = Set(ACC, IDC, MRK, CHG).union(WRITERS.map(p => ENT(p)))
  pure val ENTS: List[int] = range(0, NP).foldl([], (l, p) => if (WRITERS.contains(p)) l.append(ENT(p)) else l)

  pure val IDLE: Proc = {
    pc: "G", k: 0, kind: "", t: 0, x: 0, alone: false, ret: "",
    seen: 0, m: 0, tt: 0, si: 0, w: 0,
    vrNew: 0, coh: LOCS.mapBy(x => 0),
  }

  pure def flt(s: State, c: bool, msg: str): State =
    if (c) { ...s, faults: s.faults.union(Set(msg)) } else s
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

  pure def st(s: State, me: Proc, x: int, v: int): { s: State, me: Proc } =
    { s: { ...s, mem: s.mem.set(x, s.mem.get(x).append({ ts: s.clock, v: v })), clock: s.clock + 1 },
      me: { ...me, coh: me.coh.set(x, s.clock) } }

  // CAS / AFA / AFS / AFAND: acquire + release
  pure def rmw(s: State, me: Proc, x: int, ok: bool, nv: int): { s: State, me: Proc, old: int } = {
    val a = latest(s, x)
    val me1 = { ...me, vrNew: max2(me.vrNew, a.ts), coh: me.coh.set(x, a.ts) }
    if (ok) {
      val w = st(s, me1, x, nv)
      { s: w.s, me: w.me, old: a.v }
    } else { s: s, me: me1, old: a.v }
  }

  // the location the next step loads (all are ALOADs)
  pure def loadOf(s: State, p: int): int = {
    val me = s.procs.get(p)
    val pc = me.pc
    if (pc == "U1" or pc == "U3") IDC
    else if (pc == "F1") CHG
    else if (pc == "F2") (if (MARK == "idc") IDC else MRK)
    else if (pc == "F4") ENTS[me.si]
    else if (pc == "W1") CHG
    else NOLOC
  }

  pure def choices(s: State, p: int): int = {
    val x = loadOf(s, p)
    if (x == NOLOC or not(WEAK)) 1 else cands(s, s.procs.get(p), x, 0).length()
  }

  // the first step of unguard_map_memory
  pure val UEND = if (MARK == "late") "UA" else "U1"

  pure def canStep(s: State, p: int): bool = not(Set("end", "zz").contains(s.procs.get(p).pc))

  // wake every sleeper: it starts its wait again
  pure def wakeAll(s: State): State = {
    val sl = PIDS.filter(q => s.procs.get(q).pc == "zz")
    { ...s, woken: s.woken or sl.size() > 0,
            procs: s.procs.keys().mapBy(q => {
              val m = s.procs.get(q)
              if (m.pc == "zz") { ...m, pc: "W1" } else m }) }
  }

  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val ld = loadOf(s, p)
    val isLoad = ld != NOLOC
    val cs = if (isLoad) cands(s, me0, ld, 0) else []
    val wr = if (not(isLoad)) { ts: 0, v: 0 } else if (WEAK) cs[k] else cs[cs.length() - 1]
    val v = wr.v
    val vw = max2(me0.vrNew, wr.ts)
    val me = if (not(isLoad)) me0
             else { ...me0, vrNew: vw, coh: me0.coh.set(ld, max2(me0.coh.get(ld), vw)) }
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    // ---- a call: guard, then its body ----
    if (pc == "G") {
      val kind = CALLS[p][me.k]
      if (kind == "feed")
        s.upd(p, { ...me, kind: kind, pc: "F1" })
      else {
        // the guard and the token are one step: a writer that holds the
        // guard but has not drawn only makes other calls less often alone
        val g = rmw(s, me, ACC, true, now(s, ACC) + 1)
        val r = rmw(g.s, g.me, IDC, true, now(g.s, IDC) + 1)
        r.s.upd(p, { ...r.me, kind: kind, t: r.old, pc: if (NOTE_FIRST) "N" else "P", ret: "" })
      }
    }
    else if (pc == "P") {
      val r = rmw(s, me, ENT(p), true, me.t)
      r.s.upd(p, { ...r.me, pc: if (NOTE_FIRST) UEND else "N" })
    }
    else if (pc == "N") {
      val r = rmw(s, me, CHG, true, now(s, CHG) + 2)
      if (r.old % 2 == 1) r.s.upd(p, { ...r.me, pc: "N2" })
      else r.s.upd(p, { ...r.me, pc: if (NOTE_FIRST) "P" else UEND })
    }
    else if (pc == "N2") {
      // clear the asleep bit, then wake every sleeper
      val c = now(s, CHG)
      val r = rmw(s, me, CHG, true, c - c % 2)
      wakeAll(r.s).upd(p, { ...r.me, pc: if (NOTE_FIRST) "P" else UEND })
    }

    // ---- unguard_map_memory, with the mark ----
    else if (pc == "U1")
      s0.upd(p, { ...me, pc: "UA", x: v })
    else if (pc == "UA") {
      val r = rmw(s, me, ACC, true, now(s, ACC) - 1)
      r.s.upd(p, { ...r.me, alone: r.old == 1, pc: if (MARK == "late") "U3" else "UM" })
    }
    else if (pc == "U3")
      s0.upd(p, { ...me, pc: "UM", x: v })
    else if (pc == "UM") {
      // if alone, raise MARK to x with a CAS loop; then the call ends
      val r = if (not(me.alone)) { s: s, me: me, old: 0 }
              else rmw(s, me, MRK, now(s, MRK) < me.x, me.x)
      val s1 = if (me.alone and now(s, MRK) < me.x) { ...r.s, raised: true } else r.s
      if (me.ret == "F5")
        // the reader: T = m (MARK counts tokens below it; ID_CNTR in "idc")
        s1.upd(p, { ...r.me, pc: "W1", tt: me.m })
      else {
        val n = me.k + 1
        s1.upd(p, { ...IDLE, k: n, vrNew: r.me.vrNew, coh: r.me.coh,
                    pc: if (n == CALLS[p].length()) "end" else "G" })
      }
    }

    // ---- the reader's loop ----
    else if (pc == "F1")
      s0.upd(p, { ...me, pc: "F2", seen: v - v % 2 })
    else if (pc == "F2")
      s0.upd(p, { ...me, pc: "F3", m: v })
    else if (pc == "F3") {
      // shr_map_scan is a guarded call
      val r = rmw(s, me, ACC, true, now(s, ACC) + 1)
      r.s.upd(p, { ...r.me, pc: "F4", si: 0 })
    }
    else if (pc == "F4") {
      val s1 = if (v != 0 and v >= me.tt) { ...s0, returned: s0.returned.union(Set(v)) } else s0
      if (me.si + 1 < ENTS.length()) s1.upd(p, { ...me, si: me.si + 1 })
      else s1.upd(p, { ...me, pc: UEND, ret: "F5" })
    }
    else if (pc == "W1")
      if (v - v % 2 != me.seen) s0.upd(p, { ...me, pc: "F1" })    // changed: go round
      else s0.upd(p, { ...me, pc: "W2", w: v })
    else if (pc == "W2") {
      // CAS( CHANGES, w, w | 1 )
      val r = rmw(s, me, CHG, now(s, CHG) == me.w, me.w - me.w % 2 + 1)
      if (r.old == me.w) r.s.upd(p, { ...r.me, pc: "W3" })
      else r.s.upd(p, { ...r.me, pc: "W1" })
    }
    else if (pc == "W3")
      // futex wait: the kernel compares and sleeps atomically
      if (now(s, CHG) == me.w - me.w % 2 + 1)
        { ...s, slept: true }.upd(p, { ...me, pc: "zz" })
      else s.upd(p, { ...me, pc: "W1" })

    else s
  }

  // ---- state reduction (as in map_defer_wm.qnt) ----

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

  pure def canon(s: State): State = if (not(WEAK)) {
    // sequential consistency: only the latest write of each location matters
    { ...s, mem: LOCS.mapBy(x => [{ ts: 0, v: now(s, x) }]), clock: 1,
            procs: PIDS.mapBy(p => { ...s.procs.get(p), vrNew: 0, coh: LOCS.mapBy(x => 0) }) }
  } else {
    val mem1 = LOCS.mapBy(x => prune(s, x))
    val tss = LOCS.fold(Set(), (a, x) => a.union(mem1.get(x).foldl(Set(), (b, w) => b.union(Set(w.ts)))))
    def r(v: int): int = tss.filter(t => t <= v).size()
    { ...s,
      mem: LOCS.mapBy(x => mem1.get(x).foldl([], (l, w) => l.append({ ts: r(w.ts), v: w.v }))),
      clock: tss.size() + 1,
      procs: PIDS.mapBy(p => {
        val m = s.procs.get(p)
        { ...m, vrNew: r(m.vrNew), coh: LOCS.mapBy(x => r(m.coh.get(x))) } }) }
  }

  // ====================== state machine ======================

  var s: State

  action init = {
    s' = {
      // tokens start at 1; an entry word of 0 is empty
      mem: LOCS.mapBy(x => [{ ts: 0, v: if (x == IDC) 1 else 0 }]),
      clock: 1,
      procs: PIDS.mapBy(p => if (CALLS[p][0] == "feed") { ...IDLE, kind: "feed", pc: "F1" } else IDLE),
      returned: Set(),
      raised: false,
      slept: false,
      woken: false,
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

  /// a sleeper waits on the count as it is now, or a writer that saw the
  /// asleep bit is about to wake it
  val noLostWake = PIDS.forall(p => {
    val m = s.procs.get(p)
    m.pc == "zz" implies (now(s, CHG) - now(s, CHG) % 2 == m.seen or
                          PIDS.exists(q => s.procs.get(q).pc == "N2")) })

  /// at quiescence the value each entry holds has been returned
  val noMiss = quiescent implies ENTS.foldl(true, (a, e) =>
    a and (now(s, e) == 0 or s.returned.contains(now(s, e))))

  val safety = and { noFault, noLostWake, noMiss }

  // witnesses, expected to be VIOLATED
  val neverRaised = not(s.raised)
  val neverSlept = not(s.slept)
  val neverWoken = not(s.woken)
  val neverStale = s.stale == 0
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// a writer that writes its entry twice, against the reader
module mnw_put2 {
  import map_notify_wm(CALLS = [["put", "put"], ["feed"]], KMAX = 8,
                       NOTE_FIRST = false, MARK = "safe", WEAK = true).*
}

// two writers, one write each, against the reader: the writers' calls
// overlap, so a token can be drawn before another's and published after
module mnw_two {
  import map_notify_wm(CALLS = [["put"], ["put"], ["feed"]], KMAX = 8,
                       NOTE_FIRST = false, MARK = "safe", WEAK = true).*
}

// the two writers under sequential consistency (a quicker check of the
// interleavings alone)
module mnw_two_sc {
  import map_notify_wm(CALLS = [["put"], ["put"], ["feed"]], KMAX = 8,
                       NOTE_FIRST = false, MARK = "safe", WEAK = false).*
}

// ---- variants, expected to FAIL ----

// CHANGES bumped before the entry is published
module mnw_put2_note_first {
  import map_notify_wm(CALLS = [["put", "put"], ["feed"]], KMAX = 8,
                       NOTE_FIRST = true, MARK = "safe", WEAK = true).*
}

// the reader takes ID_CNTR as its mark: an in-flight token is skipped
module mnw_put2_idc {
  import map_notify_wm(CALLS = [["put", "put"], ["feed"]], KMAX = 8,
                       NOTE_FIRST = false, MARK = "idc", WEAK = false).*
}

// the ending call reads ID_CNTR after its AFS: a call that starts in
// between has its token counted below the mark
module mnw_two_late {
  import map_notify_wm(CALLS = [["put"], ["put"], ["feed"]], KMAX = 8,
                       NOTE_FIRST = false, MARK = "late", WEAK = false).*
}

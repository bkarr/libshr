// -*- mode: Bluespec; -*-
//
// The proposed shared_map protocol (see shared_map.qnt, rules R1 to R6)
// under an ARM-like weak memory model.
//
// shared_map.qnt is sequentially consistent: a read returns the latest value
// and a two-word value is read in one step.  Here
//
//   - every word is a separate location, so a two-word value (bucket word:
//     bitmap, version; slot: pair, token) is read by two loads and can be
//     torn
//   - a load may return an older value, within the limits of ARMv8
//
// Memory model: the view-based model of weak_mem.qnt (Promising-ARM style,
// without promises).  Memory keeps every write with a global timestamp.  A
// thread has
//
//     vrNew     lower bound on every later load
//     vRel      timestamp of its latest release store
//     coh[x]    the newest write to x it has seen or made
//
//   - a plain load of x with bound B = max( view of the address, vrNew,
//     coh[x] ) returns the last write to x at or before B, or any later one.
//     It does not raise vrNew.
//   - an ORDERED load does the same and then raises vrNew to what it read,
//     so every later load is at least as new.  In C this is an acquire load
//     (__atomic_load_n( p, __ATOMIC_ACQUIRE ), LDAR on ARM, a plain MOV on
//     x86), or ORDER_READS() before a plain load.
//   - CAS / DWCAS read the latest write and are acquire + release, as the
//     macros in src/shared_int.h are
//   - a load whose address came from an earlier load is not older than that
//     load (address dependency)
//
// PLAIN names the read sites that use plain loads; every other site is
// ordered.  PLAIN = Set() is the proposal: every load of shared map state is
// an ordered load, and a two-word value is two ordered loads, first word
// then second, with no re-read.
//
//     tab     cur and prev
//     word    the bucket word, read before the scan
//     slot    slot words, during the scan
//     pair    key and value in a pair block
//     valid   the re-reads that validate a hit or a miss
//     mig     every load made while migrating a bucket
//
// Assumption: when a call starts, the thread's view is current (its loads
// are not older than the start of the call).  Hardware reorders loads
// within a window of instructions; it does not let a load made inside a
// call observe memory as it was before the call began.  Without this, "the
// result was true at some moment during the call" is not a meaningful
// property under any weak memory model.
//
// Differences from shared_map.qnt, all of which add steps:
//
//   - two-word reads are two steps; the freeze of a slot is a load of both
//     words followed by a DWCAS
//   - the stored hash is not modelled; a helper reads the key from the pair
//   - the switches for rules R3, R5b, R5c, R5e and R6 are gone; all rules are on
//
// Not covered: promises (a thread's stores take effect in program order, no
// load buffering), the compiler, the allocator.

module shared_map_wm {

  const SCRIPTS: List[List[{ op: str, key: int }]]
  const CAP: int
  const TABLES: int
  const PAIRS: int
  const INIT: List[int]
  const PLAIN: Set[str]   // read sites that use plain loads
  const KMAX: int         // model bound: most writes one load may choose between, less 1

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    opi: int,
    key: int,
    mine: int,
    mtok: int,
    c: int,  cv: int,       // table, and the view it was read at
    wlo: int, whi: int,     // bucket word as read
    i: int,
    flo: int, ft: int,      // slot as read
    fp: int, fpv: int,      // its pair, and the view it was read at
    rv: int,
    seen: Set[int],
    gc: int,
    mt: int, mtv: int,
    mb: int,
    mi: int,
    mwlo: int,
    mlo: int, mtk: int,
    mp: int, mpv: int,
    mhk: int,
    dlo: int, dhi: int,
    mall: bool,
    ret: str,
    vrNew: int,
    vRel: int,
    coh: int -> int,
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    free: int -> bool,      // allocator state of each pair (not shared memory)
    tok: int,
    spec: int -> int,
    procs: int -> Proc,
    faults: Set[str],
  }

  pure val PIDS = 0.to(length(SCRIPTS) - 1)
  pure val SLOTS = 0.to(CAP - 1)
  pure val TABS = 0.to(TABLES - 1)
  pure val ALL_PAIRS = 0.to(PAIRS - 1)
  pure val KEYS =
    PIDS.fold(INIT.foldl(Set(), (a, k) => a.union(Set(k))),
              (a, p) => SCRIPTS[p].foldl(a, (x, o) => x.union(Set(o.key))))

  pure def nb(t: int): int = 2^t
  pure def bidx(t: int, k: int): int = k % nb(t)

  // ---- locations ----
  pure val CUR = 1
  pure val PREV = 2
  pure def PKEY(q: int): int = 100 + q * 10
  pure def PVAL(q: int): int = 101 + q * 10
  pure def WLO(t: int, b: int): int = 1000 + (t * 10 + b) * 10
  pure def WHI(t: int, b: int): int = WLO(t, b) + 1
  pure def SLO(t: int, b: int, i: int): int = 10000 + (t * 100 + b * 10 + i) * 10
  pure def SHI(t: int, b: int, i: int): int = SLO(t, b, i) + 1
  pure val NOLOC = -1

  pure val ALL_TB = TABS.map(t => 0.to(nb(t) - 1).map(b => (t, b))).flatten()
  pure val LOCS: Set[int] =
    Set(CUR, PREV)
      .union(ALL_PAIRS.map(q => Set(PKEY(q), PVAL(q))).flatten())
      .union(ALL_TB.map(tb => Set(WLO(tb._1, tb._2), WHI(tb._1, tb._2))).flatten())
      .union(ALL_TB.map(tb => SLOTS.map(i =>
               Set(SLO(tb._1, tb._2, i), SHI(tb._1, tb._2, i))).flatten()).flatten())

  // ---- encodings ----
  // bucket word, low: bitmap + 64 * frozen + 128 * done
  pure def hasBit(lo: int, i: int): bool = (lo / 2^i) % 2 == 1
  pure def bitsOf(lo: int): Set[int] = SLOTS.filter(i => hasBit(lo, i))
  pure def frozenOf(lo: int): bool = (lo / 64) % 2 == 1
  pure def doneOf(lo: int): bool = (lo / 128) % 2 == 1
  // slot, low: 0 empty, 10 + pair live, 20 + pair dead, 30 + pair frozen
  pure def stOf(x: int): int = x / 10
  pure def pairOf(x: int): int = x % 10
  pure val L = 1
  pure val D = 2
  pure val F = 3

  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def minOf(xs: Set[int], dflt: int): int =
    if (xs == Set()) dflt else xs.fold(1000, (a, x) => if (x < a) x else a)
  pure def nextIn(bits: Set[int], i: int): int = minOf(bits.filter(j => j >= i), CAP)
  pure def okPair(q: int): bool = q >= 0 and q < PAIRS

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def latest(s: State, x: int): Write = {
    val h = s.mem.get(x)
    h[h.length() - 1]
  }
  pure def now(s: State, x: int): int = latest(s, x).v

  pure def freePair(s: State, q: int): State =
    { ...s, free: s.free.set(q, true) }.flt(s.free.get(q), "double free")

  pure def valueOf(p: int, opi: int): int = 100 + 10 * p + opi

  // ---- loads ----

  pure def cands(s: State, me: Proc, x: int, va: int): List[Write] = {
    val h = s.mem.get(x)
    val bound = max2(max2(va, me.vrNew), me.coh.get(x))
    val start = h.indices().filter(i => h[i].ts <= bound)
                 .fold(0, (a, i) => if (i > a) i else a)
    h.slice(start, h.length())
  }

  // the location the next step loads, the view of its address and its site;
  // NOLOC if the step is not a load
  pure def loadOf(me: Proc): (int, int, str) = {
    val pc = me.pc
    val b = bidx(me.c, me.key)
    val db = bidx(me.mt + 1, me.mhk)
    if (pc == "S0" or pc == "G0") (CUR, 0, "tab")
    else if (pc == "S1" or pc == "G1") (PREV, 0, "tab")
    else if (pc == "B0") (WLO(me.c, b), me.cv, "word")
    else if (pc == "B0h") (WHI(me.c, b), me.cv, "word")
    else if (pc == "SC") {
      val j = nextIn(bitsOf(me.wlo), me.i)
      if (j >= CAP) (NOLOC, 0, "") else (SLO(me.c, b, j), me.cv, "slot")
    }
    else if (pc == "SCh") (SHI(me.c, b, me.i), me.cv, "slot")
    else if (pc == "SK") (if (okPair(me.fp)) PKEY(me.fp) else NOLOC, me.fpv, "pair")
    else if (pc == "GV") (if (okPair(me.fp)) PVAL(me.fp) else NOLOC, me.fpv, "pair")
    else if (pc == "GS" or pc == "SV") (SLO(me.c, b, me.i), me.cv, "valid")
    else if (pc == "GSh" or pc == "SVh") (SHI(me.c, b, me.i), me.cv, "valid")
    else if (pc == "HW" or pc == "MW") (WLO(me.c, b), me.cv, "valid")
    else if (pc == "HWh" or pc == "MWh") (WHI(me.c, b), me.cv, "valid")
    else if (pc == "M1") {
      val j = nextIn(bitsOf(me.mwlo), me.mi)
      if (j >= CAP) (NOLOC, 0, "") else (SLO(me.mt, me.mb, j), me.mtv, "mig")
    }
    else if (pc == "M1h") (SHI(me.mt, me.mb, me.mi), me.mtv, "mig")
    else if (pc == "MK") (if (okPair(me.mp)) PKEY(me.mp) else NOLOC, me.mpv, "mig")
    else if (pc == "C1") (WLO(me.mt + 1, db), me.mtv, "mig")
    else if (pc == "C1h") (WHI(me.mt + 1, db), me.mtv, "mig")
    else if (pc == "C2") (WLO(me.mt, me.mb), me.mtv, "mig")
    else (NOLOC, 0, "")
  }

  pure def choices(s: State, p: int): int = {
    val me = s.procs.get(p)
    val l = loadOf(me)
    if (l._1 == NOLOC) 1 else cands(s, me, l._1, l._2).length()
  }

  // ---- stores and atomics ----

  pure def wr(s: State, x: int, v: int, ts: int): State =
    { ...s, mem: s.mem.setBy(x, h => h.append({ ts: ts, v: v })) }

  // single-word CAS, acquire + release
  pure def cas(s: State, me: Proc, x: int, exp: int, newVal: int)
      : { ok: bool, s: State, me: Proc } = {
    val old = latest(s, x)
    val acq = max2(max2(me.vrNew, me.vRel), old.ts)
    val ts = s.clock
    if (old.v == exp)
      { ok: true, s: { ...wr(s, x, newVal, ts), clock: ts + 1 },
        me: { ...me, vrNew: acq, vRel: ts, coh: me.coh.set(x, ts) } }
    else
      { ok: false, s: s, me: { ...me, vrNew: acq } }
  }

  // DWCAS on the two words lo, lo + 1, acquire + release
  pure def dwcas(s: State, me: Proc, lo: int,
                 expLo: int, expHi: int, newLo: int, newHi: int)
      : { ok: bool, s: State, me: Proc } = {
    val a = latest(s, lo)
    val b = latest(s, lo + 1)
    val acq = max2(max2(me.vrNew, me.vRel), max2(a.ts, b.ts))
    val ts = s.clock
    if (a.v == expLo and b.v == expHi)
      { ok: true,
        s: { ...wr(wr(s, lo, newLo, ts), lo + 1, newHi, ts), clock: ts + 1 },
        me: { ...me, vrNew: acq, vRel: ts, coh: me.coh.set(lo, ts).set(lo + 1, ts) } }
    else
      { ok: false, s: s, me: { ...me, vrNew: acq } }
  }

  pure def canStep(s: State, p: int): bool = s.procs.get(p).pc != "end"

  // registers of an idle thread; its views are kept across calls
  pure def idleOf(me: Proc, opi: int): Proc = {
    pc: "idle", opi: opi, key: -1, mine: -1, mtok: 0, c: 0, cv: 0, wlo: 0, whi: 0,
    i: 0, flo: 0, ft: 0, fp: -1, fpv: 0, rv: 0, seen: Set(), gc: 0,
    mt: 0, mtv: 0, mb: 0, mi: 0, mwlo: 0, mlo: 0, mtk: 0, mp: -1, mpv: 0, mhk: 0,
    dlo: 0, dhi: 0, mall: false, ret: "",
    vrNew: me.vrNew, vRel: me.vRel, coh: me.coh,
  }

  pure def finish(s: State, p: int, me: Proc, res: str): State = {
    val seen = me.seen.union(Set(s.spec.get(me.key)))
    s.flt(res == "absent" and not(seen.contains(0)), "reported absent, never absent")
     .flt(res == "exists" and seen.forall(x => x == 0), "reported exists, never present")
     .flt(res == "value" and not(seen.contains(me.rv)), "returned a value the key never had")
     .upd(p, idleOf(me, me.opi + 1))
  }

  pure def migrate(me: Proc, t: int, tv: int, b: int, every: bool, ret: str): Proc =
    { ...me, pc: "M0", mt: t, mtv: tv, mb: b, mi: 0, mall: every, ret: ret }

  // one atomic step of thread p; k selects which admissible write a load reads
  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val l = loadOf(me0)
    val isLoad = l._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, l._1, l._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    val vw = max2(max2(l._2, me0.vrNew), w.ts)      // view the value was read at
    val me = if (not(isLoad)) me0
             else if (PLAIN.contains(l._3))
               { ...me0, coh: me0.coh.set(l._1, max2(me0.coh.get(l._1), vw)) }
             else { ...me0, vrNew: vw }
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")

    val script = SCRIPTS[p]
    val op = if (me.opi < length(script)) script[me.opi].op else ""
    val b = bidx(me.c, me.key)
    val db = bidx(me.mt + 1, me.mhk)

    if (pc == "idle")
      if (me.opi >= length(script))
        s.upd(p, { ...me, pc: "end" })
      else {
        val key = script[me.opi].key
        // the call starts with a current view
        val base = { ...me, pc: "S0", key: key, seen: Set(s.spec.get(key)),
                     vrNew: max2(me.vrNew, s.clock - 1) }
        if (op == "add" or op == "put") {
          val q = minOf(ALL_PAIRS.filter(x => s.free.get(x)), -1)
          if (q < 0)
            s.flt(true, "out of pairs").upd(p, { ...me, pc: "end" })
          else {
            // fill a private pair with plain stores
            val t = s.clock
            { ...wr(wr(s, PKEY(q), key, t), PVAL(q), valueOf(p, me.opi), t + 1),
              clock: t + 2, tok: s.tok + 1, free: s.free.set(q, false) }
              .upd(p, { ...base, mine: q, mtok: s.tok,
                        coh: me.coh.set(PKEY(q), t).set(PVAL(q), t + 1) })
          }
        } else
          s.upd(p, base)
      }

    // ---- locate the table ---------------------------------------------
    else if (pc == "S0")
      s0.upd(p, { ...me, pc: "S1", c: v, cv: vw })
    else if (pc == "S1")
      if (v > me.c) s0.upd(p, { ...me, pc: "S0" })
      else if (v < me.c) s0.upd(p, migrate(me, v, vw, bidx(v, me.key), false, "B0"))
      else s0.upd(p, { ...me, pc: "B0" })

    // ---- scan the bucket ----------------------------------------------
    else if (pc == "B0")
      s0.upd(p, { ...me, pc: "B0h", wlo: v })
    else if (pc == "B0h")
      if (frozenOf(me.wlo)) s0.upd(p, { ...me, pc: "S0" })
      else s0.upd(p, { ...me, pc: "SC", whi: v, i: 0, fp: -1 })
    else if (pc == "SC") {
      val j = nextIn(bitsOf(me.wlo), me.i)
      if (j >= CAP)
        s.upd(p, { ...me, pc: if (op == "get" or op == "remove") "MW" else "CL" })
      else if (stOf(v) == L)
        s0.upd(p, { ...me, pc: "SCh", i: j, flo: v, fp: pairOf(v), fpv: vw })
      else if (stOf(v) == F)
        s0.upd(p, { ...me, pc: "S0" })
      else
        s0.upd(p, { ...me, i: j + 1 })
    }
    else if (pc == "SCh")
      s0.upd(p, { ...me, pc: "SK", ft: v })
    else if (pc == "SK")
      if (isLoad and v == me.key)
        s0.upd(p, { ...me, pc: if (op == "get") "GV" else if (op == "add") "GS" else "HW" })
      else
        // R4b: a mismatch counts only if the slot is unchanged
        s0.upd(p, { ...me, pc: "SV" })
    else if (pc == "SV")
      s0.upd(p, { ...me, pc: if (v == me.flo) "SVh" else "B0" })
    else if (pc == "SVh")
      s0.upd(p, if (v == me.ft) { ...me, pc: "SC", i: me.i + 1 } else { ...me, pc: "B0" })

    // ---- hit ----------------------------------------------------------
    else if (pc == "GV")
      s0.upd(p, { ...me, pc: "GS", rv: v })
    else if (pc == "GS")
      s0.upd(p, { ...me, pc: if (v == me.flo) "GSh" else "B0" })
    else if (pc == "GSh")
      s0.upd(p, { ...me, pc: if (v == me.ft) "HW" else "B0" })
    else if (pc == "HW")
      s0.upd(p, { ...me, pc: if (v == me.wlo) "HWh" else "B0" })
    else if (pc == "HWh")
      s0.upd(p, { ...me, pc: if (v == me.whi) "HX" else "B0" })
    else if (pc == "HX")
      if (op == "get")
        s.finish(p, me, "value")
      else if (op == "add")
        s.freePair(me.mine).finish(p, me, "exists")
      else if (op == "put") {
        val r = dwcas(s, me, SLO(me.c, b, me.i), me.flo, me.ft, 10 * L + me.mine, me.mtok)
        if (r.ok)
          { ...r.s, spec: r.s.spec.set(me.key, valueOf(p, me.opi)) }
            .upd(p, { ...r.me, pc: "PF" })
        else r.s.upd(p, { ...r.me, pc: "B0" })
      } else {
        val r = dwcas(s, me, SLO(me.c, b, me.i), me.flo, me.ft, 10 * D + me.fp, me.ft)
        if (r.ok)
          { ...r.s, spec: r.s.spec.set(me.key, 0) }.upd(p, { ...r.me, pc: "RF" })
        else r.s.upd(p, { ...r.me, pc: "B0" })
      }
    else if (pc == "PF")
      s.freePair(me.fp).finish(p, me, "ok")
    else if (pc == "RF")
      s.freePair(me.fp).upd(p, { ...me, pc: "RC" })
    else if (pc == "RC") {
      // clear the bit, unless the bucket has been frozen for growth
      val lo = now(s, WLO(me.c, b))
      val hi = now(s, WHI(me.c, b))
      val r = if (frozenOf(lo)) dwcas(s, me, WLO(me.c, b), -1, -1, 0, 0)
              else dwcas(s, me, WLO(me.c, b), lo, hi, lo - 2^me.i, hi + 1)
      r.s.upd(p, { ...r.me, pc: "RE" })
    }
    else if (pc == "RE") {
      val r = dwcas(s, me, SLO(me.c, b, me.i), 10 * D + me.fp, me.ft, 0, me.ft)    // R5e
      r.s.finish(p, r.me, "ok")
    }

    // ---- miss ---------------------------------------------------------
    else if (pc == "MW")
      s0.upd(p, { ...me, pc: if (v == me.wlo) "MWh" else "B0" })
    else if (pc == "MWh")
      if (v == me.whi) s0.finish(p, me, "absent")
      else s0.upd(p, { ...me, pc: "B0" })
    else if (pc == "CL") {
      // claim an empty, unpublished slot: DWCAS (0, t) -> mine, where t is
      // the token of the entry it had, or 0 (R5e). The C loads t; if it is
      // out of date the DWCAS fails and the next slot is tried
      val free = SLOTS.filter(j => not(hasBit(me.wlo, j)) and
                                   now(s, SLO(me.c, b, j)) == 0)
      val j = minOf(free, -1)
      if (j < 0)
        s.upd(p, { ...me, pc: "G0" })
      else {
        val r = dwcas(s, me, SLO(me.c, b, j), 0, now(s, SHI(me.c, b, j)), 10 * L + me.mine, me.mtok)
        r.s.upd(p, { ...r.me, pc: "PB", i: j })
      }
    }
    else if (pc == "PB") {
      // publish
      val r = dwcas(s, me, WLO(me.c, b), me.wlo, me.whi, me.wlo + 2^me.i, me.whi + 1)
      if (r.ok)
        { ...r.s, spec: r.s.spec.set(me.key, valueOf(p, me.opi)) }.finish(p, r.me, "ok")
      else r.s.upd(p, { ...r.me, pc: "WD" })
    }
    else if (pc == "WD") {
      val r = dwcas(s, me, SLO(me.c, b, me.i), 10 * L + me.mine, me.mtok, 0, me.mtok)
      r.s.upd(p, { ...r.me, pc: "B0" })
    }

    // ---- bucket full: grow --------------------------------------------
    else if (pc == "G0")
      s0.upd(p, { ...me, pc: "G1", gc: v, mtv: vw })
    else if (pc == "G1")
      if (v > me.gc) s0.upd(p, { ...me, pc: "G0" })
      else if (v < me.gc) s0.upd(p, migrate(me, v, vw, 0, true, "S0"))
      else if (me.gc + 1 >= TABLES) s0.freePair(me.mine).finish(p, me, "nomem")
      else s0.upd(p, { ...me, pc: "G2" })
    else if (pc == "G2") {
      val r = cas(s, me, CUR, me.gc, me.gc + 1)
      r.s.upd(p, migrate(r.me, me.gc, me.mtv, 0, true, "S0"))
    }

    // ---- migrate bucket (mt, mb) --------------------------------------
    else if (pc == "M0") {
      val lo = now(s, WLO(me.mt, me.mb))
      val hi = now(s, WHI(me.mt, me.mb))
      if (doneOf(lo)) {
        val r = dwcas(s, me, WLO(me.mt, me.mb), -1, -1, 0, 0)
        r.s.upd(p, { ...r.me, pc: "MN" })
      } else if (frozenOf(lo)) {
        val r = dwcas(s, me, WLO(me.mt, me.mb), -1, -1, 0, 0)
        r.s.upd(p, { ...r.me, pc: "M1", mwlo: lo, mi: 0 })
      } else {
        val r = dwcas(s, me, WLO(me.mt, me.mb), lo, hi, lo + 64, hi + 1)
        r.s.upd(p, { ...r.me, pc: "M1", mwlo: lo + 64, mi: 0 })
      }
    }
    else if (pc == "M1") {
      val j = nextIn(bitsOf(me.mwlo), me.mi)
      if (j >= CAP)
        s.upd(p, { ...me, pc: "M9" })
      else if (stOf(v) == L or stOf(v) == F)
        s0.upd(p, { ...me, pc: "M1h", mi: j, mlo: v, mp: pairOf(v), mpv: vw })
      else
        s0.upd(p, { ...me, mi: j + 1 })
    }
    else if (pc == "M1h")
      s0.upd(p, { ...me, pc: if (stOf(me.mlo) == L) "M1f" else "MK", mtk: v })
    else if (pc == "M1f") {
      // freeze the slot
      val r = dwcas(s, me, SLO(me.mt, me.mb, me.mi), me.mlo, me.mtk, 10 * F + me.mp, me.mtk)
      r.s.upd(p, { ...r.me, pc: if (r.ok) "MK" else "M1" })
    }
    else if (pc == "MK")
      // the key decides the destination bucket
      s0.upd(p, { ...me, pc: "C1", mhk: if (isLoad and v >= 0) v else 0 })
    else if (pc == "C1")
      s0.upd(p, { ...me, pc: "C1h", dlo: v })
    else if (pc == "C1h")
      s0.upd(p, { ...me, pc: "C2", dhi: v })
    else if (pc == "C2")
      if (doneOf(v)) s0.upd(p, { ...me, pc: "MN" })
      else if (hasBit(me.dlo, me.mi)) s0.upd(p, { ...me, pc: "M1", mi: me.mi + 1 })
      else s0.upd(p, { ...me, pc: "C4" })
    else if (pc == "C4") {
      // R5e: only into a slot that was never used
      val r = dwcas(s, me, SLO(me.mt + 1, db, me.mi), 0, 0, 10 * L + me.mp, me.mtk)
      r.s.upd(p, { ...r.me, pc: "C5" })
    }
    else if (pc == "C5") {
      val r = dwcas(s, me, WLO(me.mt + 1, db), me.dlo, me.dhi, me.dlo + 2^me.mi, me.dhi + 1)
      if (r.ok) r.s.upd(p, { ...r.me, pc: "M1", mi: me.mi + 1 })
      else r.s.upd(p, { ...r.me, pc: "C1" })
    }
    else if (pc == "M9") {
      val lo = now(s, WLO(me.mt, me.mb))
      val r = cas(s, me, WLO(me.mt, me.mb), lo, if (doneOf(lo)) lo else lo + 128)
      r.s.upd(p, { ...r.me, pc: "MN" })
    }
    else if (pc == "MN")
      if (me.mall and me.mb + 1 < nb(me.mt))
        s.upd(p, { ...me, pc: "M0", mb: me.mb + 1, mi: 0 })
      else if (me.mall)
        s.upd(p, { ...me, pc: "MP" })
      else
        s.upd(p, { ...me, pc: me.ret })
    else if (pc == "MP") {
      val r = cas(s, me, PREV, me.mt, me.mt + 1)
      r.s.upd(p, { ...r.me, pc: me.ret })
    }
    else s
  }

  pure def observe(s: State): State =
    { ...s, procs: s.procs.keys().mapBy(q => {
        val m = s.procs.get(q)
        if (m.pc == "idle" or m.pc == "end") m
        else { ...m, seen: m.seen.union(Set(s.spec.get(m.key))) } }) }

  var s: State

  pure val N0 = length(INIT)

  pure def initVal(x: int): int =
    if (x == WLO(0, 0)) 2^N0 - 1
    else if (x == WHI(0, 0)) N0
    else if (0.to(N0 - 1).exists(q => x == SLO(0, 0, q))) 10 * L + (x - 10000) / 10
    else if (0.to(N0 - 1).exists(q => x == SHI(0, 0, q))) (x - 10001) / 10 + 1
    else if (0.to(N0 - 1).exists(q => x == PKEY(q))) INIT[(x - 100) / 10]
    else if (0.to(N0 - 1).exists(q => x == PVAL(q))) 50 + (x - 101) / 10
    else if (ALL_PAIRS.exists(q => x == PKEY(q))) -1
    else 0

  action init = {
    s' = {
      mem: LOCS.mapBy(x => [{ ts: 0, v: initVal(x) }]),
      clock: 1,
      free: ALL_PAIRS.mapBy(q => q >= N0),
      tok: N0 + 1,
      spec: KEYS.mapBy(k => {
        val at = 0.to(N0 - 1).filter(q => INIT[q] == k)
        if (at == Set()) 0 else 50 + minOf(at, 0) }),
      procs: PIDS.mapBy(p => idleOf(
        { ...idleOf0, coh: LOCS.mapBy(x => 0) }, 0)),
      faults: Set(),
    }
  }

  pure val idleOf0: Proc = {
    pc: "idle", opi: 0, key: -1, mine: -1, mtok: 0, c: 0, cv: 0, wlo: 0, whi: 0,
    i: 0, flo: 0, ft: 0, fp: -1, fpv: 0, rv: 0, seen: Set(), gc: 0,
    mt: 0, mtv: 0, mb: 0, mi: 0, mwlo: 0, mlo: 0, mtk: 0, mp: -1, mpv: 0, mhk: 0,
    dlo: 0, dhi: 0, mall: false, ret: "",
    vrNew: 0, vRel: 0, coh: Map(),
  }

  val quiescent = PIDS.forall(p => s.procs.get(p).pc == "end")

  action step = any {
    {
      nondet p = oneOf(PIDS)
      nondet k = oneOf(0.to(KMAX))
      all {
        canStep(s, p),
        k < choices(s, p),
        s' = observe(advance(s, p, k)),
      }
    },
    all { quiescent, s' = s },
  }

  // ---- properties, on the latest contents of memory -------------------

  val curT = now(s, CUR)
  val prevT = now(s, PREV)

  val visibleBuckets: Set[(int, int)] =
    0.to(nb(curT) - 1).map(b => (curT, b)).union(
      if (prevT < curT)
        0.to(nb(prevT) - 1).filter(b => not(doneOf(now(s, WLO(prevT, b)))))
          .map(b => (prevT, b))
      else Set())

  // published live entries, as (pair, token)
  val entries: Set[(int, int)] =
    visibleBuckets.map(tb =>
      bitsOf(now(s, WLO(tb._1, tb._2)))
        .filter(i => { val x = now(s, SLO(tb._1, tb._2, i))
                       stOf(x) == L or stOf(x) == F })
        .map(i => (pairOf(now(s, SLO(tb._1, tb._2, i))), now(s, SHI(tb._1, tb._2, i)))))
      .flatten()

  val noFault = s.faults == Set()

  val noDangling = entries.forall(e => not(s.free.get(e._1)))

  val matchesSpec = KEYS.forall(k => {
    val vals = entries.filter(e => now(s, PKEY(e._1)) == k).map(e => now(s, PVAL(e._1)))
    vals == (if (s.spec.get(k) == 0) Set() else Set(s.spec.get(k))) })

  val noLeak = quiescent implies and {
    ALL_PAIRS.filter(q => not(s.free.get(q))) == entries.map(e => e._1),
    0.to(nb(curT) - 1).forall(b => SLOTS.forall(i => {
      val x = now(s, SLO(curT, b, i))
      if (hasBit(now(s, WLO(curT, b)), i)) stOf(x) == L else x == 0 })),
  }

  // witnesses, expected to be violated
  val neverGrown = not(quiescent and prevT == TABLES - 1 and TABLES > 1)
  val neverQuiet = not(quiescent)
  // some load had more than one write to choose from
  val neverStale = PIDS.forall(p => choices(s, p) <= 1)

  // witness, expected to be VIOLATED: a late helper is about to write a slot
  // that has been copied to, removed and emptied since it looked (R5e)
  val neverLate = PIDS.forall(p => {
    val m = s.procs.get(p)
    m.pc == "C4" implies {
      val t = m.mt + 1
      val b = m.mhk % nb(t)
      not(now(s, SLO(t, b, m.mi)) == 0 and now(s, SHI(t, b, m.mi)) != 0)
    }
  })

  val safety = and { noFault, noDangling, matchesSpec, noLeak }
}

// ---------------------------------------------------------------------
// Every load ordered (the proposal)
// ---------------------------------------------------------------------

module wmap_churn {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0], PLAIN = Set(), KMAX = 6).*
}

module wmap_churn3 {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0], PLAIN = Set(), KMAX = 8).*
}

module wmap_add_add {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 0 }], [{ op: "add", key: 0 }],
               [{ op: "remove", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [], PLAIN = Set(), KMAX = 8).*
}

module wmap_grow_get {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "get", key: 0 }, { op: "get", key: 2 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set(), KMAX = 6).*
}

module wmap_grow_put {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "put", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1], PLAIN = Set(), KMAX = 6).*
}

module wmap_grow_remove {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set(), KMAX = 6).*
}

module wmap_grow_grow {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1], PLAIN = Set(), KMAX = 6).*
}

// a helper that is late for a key others have moved and removed (R5e)
module wmap_grow_late {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }, { op: "remove", key: 0 }], [{ op: "remove", key: 0 }],
               [{ op: "get", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set(), KMAX = 8).*
}

module wmap_grow_3 {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }],
               [{ op: "remove", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1], PLAIN = Set(), KMAX = 8).*
}

module wmap_reuse {
  import shared_map_wm(
    SCRIPTS = [[{ op: "put", key: 0 }], [{ op: "add", key: 1 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0], PLAIN = Set(), KMAX = 8).*
}

// ---------------------------------------------------------------------
// Every load plain
// ---------------------------------------------------------------------

module wmap_churn_plain {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0],
    PLAIN = Set("tab", "word", "slot", "pair", "valid", "mig"), KMAX = 6).*
}

module wmap_churn3_plain {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0],
    PLAIN = Set("tab", "word", "slot", "pair", "valid", "mig"), KMAX = 8).*
}

module wmap_grow_remove_plain {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1],
    PLAIN = Set("tab", "word", "slot", "pair", "valid", "mig"), KMAX = 6).*
}

module wmap_grow_grow_plain {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    PLAIN = Set("tab", "word", "slot", "pair", "valid", "mig"), KMAX = 6).*
}

// ---------------------------------------------------------------------
// One read site plain, every other site ordered: which sites need it
// ---------------------------------------------------------------------

module wmap_grow_remove_p_tab {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set("tab"), KMAX = 6).*
}

module wmap_grow_grow_p_tab {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1], PLAIN = Set("tab"), KMAX = 6).*
}

module wmap_churn_p_word {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0], PLAIN = Set("word"), KMAX = 6).*
}

module wmap_churn3_p_word {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0], PLAIN = Set("word"), KMAX = 8).*
}

module wmap_grow_remove_p_word {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set("word"), KMAX = 6).*
}

module wmap_churn_p_slot {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0], PLAIN = Set("slot"), KMAX = 6).*
}

module wmap_churn3_p_slot {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0], PLAIN = Set("slot"), KMAX = 8).*
}

module wmap_grow_remove_p_slot {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set("slot"), KMAX = 6).*
}

module wmap_churn_p_pair {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0], PLAIN = Set("pair"), KMAX = 6).*
}

module wmap_churn3_p_pair {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0], PLAIN = Set("pair"), KMAX = 8).*
}

module wmap_grow_remove_p_pair {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set("pair"), KMAX = 6).*
}

module wmap_churn_p_valid {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0], PLAIN = Set("valid"), KMAX = 6).*
}

module wmap_churn3_p_valid {
  import shared_map_wm(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0], PLAIN = Set("valid"), KMAX = 8).*
}

module wmap_grow_remove_p_valid {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set("valid"), KMAX = 6).*
}

module wmap_grow_remove_p_mig {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1], PLAIN = Set("mig"), KMAX = 6).*
}

module wmap_grow_grow_p_mig {
  import shared_map_wm(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1], PLAIN = Set("mig"), KMAX = 6).*
}

// -*- mode: Bluespec; -*-
//
// Quint model of a PROPOSED bucket and growth protocol for shared_map.
//
// This is a design model.  It does not describe src/shared_map.c as it is;
// it describes the protocol that code would be rewritten to follow, so the
// protocol can be checked before any C is written.
//
// Structure (as in the existing code)
//
//   table     2^t buckets; tables only grow, by doubling
//   bucket    one word (bitmap, version) plus CAP slots, each a
//             (pair, token) double word with a stored hash
//   pair      an immutable key/value block; an update allocates a new block
//   token     unique per pair, never reused
//
// The rules of the protocol
//
//   R1  A slot is published only by setting its bit with a CAS on the bucket
//       word, which also bumps the version.  Inserts are therefore serialised
//       per bucket, which is what keeps keys unique.
//
//   R2  The slot word decides an entry's value and its death.
//         replace:  DWCAS (pair, token)       -> (new pair, new token)
//         remove:   DWCAS (pair, token) live  -> dead, then clear the bit,
//                   then empty the slot
//       A dead slot is absent.  Nobody waits for the remover to finish.
//
//   R3  A hit is acted on only after the bucket word has been re-read and
//       found unchanged since before the scan.  This rules out acting on a
//       slot that has been recycled and claimed but not yet published.
//
//   R4  Readers copy, then validate: the slot must still hold the same
//       (pair, token) and the bucket word must be unchanged.  Pairs are
//       freed immediately; there are no accessor counts.
//
//   R4b A key comparison that does NOT match is trusted only if the slot
//       still holds the same (pair, token) afterwards.  The block may have
//       been freed and reused for another key in between, and the key it
//       was compared with may still be in the map under a new pair.
//
//   Eviction (a map with a size limit; evict_for_space and evict_oldest
//   in the C).  The allocator is abstracted to the pool of pairs; its own
//   model is split_alloc.qnt.
//
//   E1  No pair left: scan buckets from a shared hand, each after its old
//       bucket has been migrated (R6); choose the entry with the lowest
//       token; mark it dead exactly as a remove does; clear its bit; empty
//       its slot.  The evictor then owns the pair and uses it for its own
//       entry.  It is never returned to the allocator in between.
//   E2  Bucket full and no table to grow into: evict the entry with the
//       lowest token from that bucket, and free its pair.
//   E3  An entry is a candidate only if the bucket word is unchanged after
//       the bucket's slots were read.  Otherwise the slot may hold another
//       thread's claim that is not yet published, and taking its pair
//       would give one pair to two owners.
//
//   Scan (shr_map_scan).  The cursor is a position in reverse-bit order of
//   the largest table; its bucket in a table is the low bits of the
//   position reversed, so it stays valid as the index doubles.
//
//   S1  Walk buckets in cursor order; read a bucket of the current table
//       only after its old bucket has been migrated (R6).
//   S2  Copy the pair, then re-read the slot: it must hold the same entry.
//       A key outside the filter is trusted only then (R4b).
//   S3  Re-read the bucket word before returning an entry (R3).
//
//   With EVICT false (a map without a limit, or one created to fail when
//   full) an add or put that finds no pair, or a full bucket and no table
//   to grow into, is refused: it returns "nomem" and changes nothing.
//
//   R5  Growth.  A new table is installed with a CAS on `cur`.  Each bucket
//       of the old table is then migrated by any number of helpers:
//         a. freeze the bucket word (no bit can change afterwards)
//         b. freeze each live slot with a DWCAS (no replace or remove can
//            succeed on it afterwards)
//         c. copy slot i to slot i of its destination bucket: read the
//            destination word, check the old bucket is not done, write the
//            slot if it was never used (R5e), publish bit i with a CAS on
//            the word just read
//         d. mark the old bucket done
//       Old slot i always goes to destination slot i, so helpers cannot
//       collide and a destination bit says "already copied".
//
//   R5e A slot that is emptied keeps the token of the entry it had, and a
//       helper writes only into a slot that was never used (no pair, token
//       0).  Otherwise a helper that read the destination word in time and
//       then stopped finds the slot empty again after the entry was copied
//       and removed, and writes it back.  It is not published, but another
//       remove or replace that read the slot before then finds the entry it
//       expects and succeeds as well: one pair is freed twice.
//
//   R6  An operation that sees growth in progress first migrates the old
//       bucket for its key, then works in the new table.  So nothing touches
//       a destination entry before its source bucket is done.
//
// Granularity: one step per read or write of shared memory, with these
// reductions, each sound for safety because a failed attempt has no effect:
//
//   - a read-then-CAS retry loop that depends on nothing else (freeze a word,
//     freeze a slot, clear a bit, set done, empty a slot) is one step
//   - allocating and filling a private pair is one step
//   - the allocator and table allocation are not modelled; a table index
//     stands for a table, and a loser of the `cur` race frees nothing visible
//
// Checked with a ghost map `spec`, updated at the linearisation points
// (publish CAS, replace DWCAS, dead DWCAS):
//
//   - the visible entries always equal `spec`
//   - every result of a get, a failed add or a failed remove was true of
//     `spec` at some moment during the call
//   - no visible entry refers to a freed or reused pair; no double free
//   - at quiescence no pair is leaked and no slot is stranded

module shared_map {

  // one list of operations per process
  const SCRIPTS: List[List[{ op: str, key: int }]]

  const CAP: int          // slots per bucket
  const TABLES: int       // tables that exist; table t has 2^t buckets
  const PAIRS: int        // pair blocks available
  const INIT: List[int]   // keys present at the start, in table 0

  // Protocol switches.  All true is the protocol; each false removes one
  // rule, to show the model detects its absence.
  const FREEZE_SLOTS: bool    // R5b
  const READ_THEN_DONE: bool  // R5c order: read destination word, then check done
  const VALIDATE_WORD: bool   // R3
  const HELP_FIRST: bool      // R6
  const CHECK_MISMATCH: bool  // R4b
  const EVICT: bool           // E1, E2: evict instead of refusing for lack of memory
  const EVICT_VALIDATE: bool  // E3
  const SCAN_VALIDATE: bool   // S2: a scan re-reads the slot after copying the pair
  const KEEP_TOKEN: bool      // R5e: an emptied slot keeps its token

  type Slot = { pair: int, tok: int, st: str, hk: int }   // st: E L D F
  type Word = { bits: Set[int], ver: int, frozen: bool, done: bool }
  type Pair = { key: int, v: int, free: bool }

  type Proc = {
    pc: str,
    opi: int,           // index of the current operation
    key: int,
    mine: int,          // pair allocated by this add/put, or -1
    mtok: int,
    c: int,             // table being worked on
    w: Word,            // bucket word read before the scan
    i: int,             // slot index
    fp: int,            // pair and token read from the slot
    ft: int,
    rv: int,            // value copied by get
    seen: Set[int],     // values spec(key) has had during this call (0 = absent)
    gc: int,            // growth: cur as read
    // migration
    mt: int,            // old table
    mb: int,            // old bucket
    mi: int,            // slot index
    mw: Word,           // frozen old word
    mp: int,            // entry being copied
    mtk: int,
    mhk: int,
    dw: Word,           // destination word
    wrote: bool,        // this helper wrote the destination slot
    mall: bool,         // migrate every bucket and finish the growth
    ret: str,
    // eviction
    emem: bool,         // true: E1, for memory; false: E2, own bucket is full
    et: int,            // table and bucket being scanned
    eb: int,
    ew: Word,           // its word as read
    ei: int,            // slot being examined
    en: int,            // buckets scanned
    etry: int,          // attempts
    vi: int,            // victim: slot, pair, token
    vp: int,
    vt: int,
    // scan
    scanning: bool,
    sr: int,            // cursor: position in reverse-bit order of the largest table
    pk: int,            // key copied from the pair
    st0: int,           // table current when the scan started
    sabs: Set[int],     // ghost: keys absent at some moment of the scan
    sret: Set[int],     // ghost: keys returned
    sseen: int -> Set[int],  // ghost: values each key had during the scan
  }

  type State = {
    cur: int,
    prev: int,
    words: int -> Word,     // by wk(t, b)
    slots: int -> Slot,     // by sk(t, b, i)
    pairs: int -> Pair,
    tok: int,
    hand: int,              // next bucket to scan for eviction
    evicted: int,           // ghost: evictions made
    refused: int,           // ghost: calls refused for lack of a pair
    scans: int,             // ghost: scans finished
    scanGrew: bool,         // ghost: a scan finished in a larger table than it began in
    sdups: int,             // ghost: keys a scan returned more than once
    spec: int -> int,       // ghost: key -> value, 0 = absent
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
  pure def wk(t: int, b: int): int = t * 10 + b
  pure def sk(t: int, b: int, i: int): int = t * 100 + b * 10 + i
  pure val ALL_WK = TABS.map(t => 0.to(nb(t) - 1).map(b => wk(t, b))).flatten()
  pure val ALL_SK =
    TABS.map(t => 0.to(nb(t) - 1).map(b => SLOTS.map(i => sk(t, b, i))).flatten()).flatten()

  pure val W0: Word = { bits: Set(), ver: 0, frozen: false, done: false }
  pure val EMPTY: Slot = { pair: -1, tok: 0, st: "E", hk: -1 }

  pure val IDLE: Proc = {
    pc: "idle", opi: 0, key: -1, mine: -1, mtok: 0, c: 0, w: W0, i: 0,
    fp: -1, ft: 0, rv: 0, seen: Set(), gc: 0,
    mt: 0, mb: 0, mi: 0, mw: W0, mp: -1, mtk: 0, mhk: -1, dw: W0,
    wrote: false, mall: false, ret: "",
    emem: false, et: 0, eb: 0, ew: W0, ei: 0, en: 0, etry: 0, vi: -1, vp: -1, vt: 0,
    scanning: false, sr: 0, pk: -1, st0: 0, sabs: Set(), sret: Set(), sseen: Map(),
  }

  // what a slot becomes when it is emptied (R5e); before 0.21.7 it became
  // EMPTY again, as if it had never been used
  pure def emptied(tok: int): Slot = if (KEEP_TOKEN) { ...EMPTY, tok: tok } else EMPTY

  pure def minOf(xs: Set[int], dflt: int): int =
    if (xs == Set()) dflt else xs.fold(1000, (a, x) => if (x < a) x else a)

  // smallest member of bits that is >= i, or CAP
  pure def nextIn(bits: Set[int], i: int): int = minOf(bits.filter(j => j >= i), CAP)

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def setSlot(s: State, k: int, x: Slot): State =
    { ...s, slots: s.slots.set(k, x) }

  pure def setWord(s: State, k: int, x: Word): State =
    { ...s, words: s.words.set(k, x) }

  pure def freePair(s: State, q: int): State =
    { ...s, pairs: s.pairs.setBy(q, b => { ...b, free: true }) }
      .flt(s.pairs.get(q).free, "double free")

  // value written by operation opi of process p
  pure def valueOf(p: int, opi: int): int = 100 + 10 * p + opi

  pure def canStep(s: State, p: int): bool = s.procs.get(p).pc != "end"

  // the operation returns: check what it reports against what spec(key) was
  // at some moment during the call
  pure def finish(s: State, p: int, me: Proc, res: str): State = {
    val seen = me.seen.union(Set(s.spec.get(me.key)))
    s.flt(res == "absent" and not(seen.contains(0)), "reported absent, never absent")
     .flt(res == "exists" and seen.forall(x => x == 0), "reported exists, never present")
     .flt(res == "value" and not(seen.contains(me.rv)), "returned a value the key never had")
     .upd(p, { ...IDLE, opi: me.opi + 1 })
  }

  // ---- scan cursor ---------------------------------------------------
  // The cursor is a position in reverse-bit order of the largest table, of
  // SB bits.  Its bucket in table t is the low t bits of the position
  // reversed, so the buckets a bucket of table t splits into when the table
  // doubles are adjacent, and the cursor stays valid as the index grows.
  pure val SB = TABLES - 1
  pure def rev(r: int): int =
    if (SB == 0) 0
    else 0.to(SB - 1).fold(0, (a, j) => if ((r / 2^j) % 2 == 1) a + 2^(SB - 1 - j) else a)
  pure def scanBucket(t: int, r: int): int = rev(r) % nb(t)
  // the first position past the block of bucket scanBucket(t, r)
  pure def scanNext(t: int, r: int): int = {
    val block = 2^(SB - t)
    (r / block + 1) * block
  }

  // a scan with filter f returns keys >= f (the model's prefix)
  pure def scanned(f: int, k: int): bool = k >= f

  // the scan ends: every key present throughout it must have been returned
  pure def finishScan(s: State, p: int, me: Proc): State =
    { ...s, scans: s.scans + 1, scanGrew: s.scanGrew or me.c > me.st0 }
      .flt(KEYS.exists(k => scanned(me.key, k) and not(me.sabs.contains(k)) and
                            not(me.sret.contains(k))),
           "scan missed a key present throughout")
      .upd(p, { ...IDLE, opi: me.opi + 1 })

  // start migrating bucket b of table t
  pure def migrate(me: Proc, t: int, b: int, every: bool, ret: str): Proc =
    { ...me, pc: "M0", mt: t, mb: b, mi: 0, mall: every, ret: ret, wrote: false }

  pure def advance(s: State, p: int): State = {
    val me = s.procs.get(p)
    val pc = me.pc
    val script = SCRIPTS[p]
    val op = if (me.opi < length(script)) script[me.opi].op else ""
    val bk = wk(me.c, bidx(me.c, me.key))               // bucket word
    val sl = sk(me.c, bidx(me.c, me.key), me.i)         // slot i of it
    val ok = wk(me.mt, me.mb)                           // old bucket word
    val osl = sk(me.mt, me.mb, me.mi)                   // old slot
    val db = bidx(me.mt + 1, me.mhk)                    // destination bucket
    val dk = wk(me.mt + 1, db)
    val dsl = sk(me.mt + 1, db, me.mi)                  // destination slot

    if (pc == "idle")
      if (me.opi >= length(script))
        s.upd(p, { ...me, pc: "end" })
      else {
        val k = script[me.opi].key
        val base = { ...me, pc: "S0", key: k, seen: Set(s.spec.get(k)) }
        if (op == "scan")
          s.upd(p, { ...base, pc: "Q0", scanning: true, sr: 0, i: 0, st0: s.cur,
                     sabs: KEYS.filter(x => s.spec.get(x) == 0), sret: Set(),
                     sseen: KEYS.mapBy(x => Set(s.spec.get(x))) })
        else if (op == "add" or op == "put") {
          // allocate and fill a private pair
          val q = minOf(ALL_PAIRS.filter(x => s.pairs.get(x).free), -1)
          if (q < 0 and EVICT)
            s.upd(p, { ...base, pc: "EV0", emem: true, etry: 0, en: 0 })
          else if (q < 0)
            // refused: nothing was taken, so nothing changes
            { ...s, refused: s.refused + 1 }.finish(p, base, "nomem")
          else
            { ...s, tok: s.tok + 1,
              pairs: s.pairs.set(q, { key: k, v: valueOf(p, me.opi), free: false }) }
              .upd(p, { ...base, mine: q, mtok: s.tok })
        } else
          s.upd(p, base)
      }

    // ---- locate the table ---------------------------------------------
    else if (pc == "S0")
      s.upd(p, { ...me, pc: "S1", c: s.cur })
    else if (pc == "S1")
      if (s.prev > me.c)
        s.upd(p, { ...me, pc: "S0" })
      else if (s.prev < me.c and HELP_FIRST)
        s.upd(p, migrate(me, s.prev, bidx(s.prev, me.key), false, "B0"))
      else
        s.upd(p, { ...me, pc: "B0" })

    // ---- scan the bucket ----------------------------------------------
    else if (pc == "B0") {
      val w = s.words.get(bk)
      if (w.frozen) s.upd(p, { ...me, pc: "S0" })
      else s.upd(p, { ...me, pc: "SC", w: w, i: 0, fp: -1 })
    }
    else if (pc == "SC") {
      val j = nextIn(me.w.bits, me.i)
      if (j >= CAP)
        s.upd(p, { ...me, pc: "NM" })
      else {
        val x = s.slots.get(sk(me.c, bidx(me.c, me.key), j))
        if (x.st == "L") s.upd(p, { ...me, pc: "SK", i: j, fp: x.pair, ft: x.tok })
        else if (x.st == "F") s.upd(p, { ...me, pc: "S0" })
        else s.upd(p, { ...me, i: j + 1 })
      }
    }
    else if (pc == "SK")
      // read the key from the pair block, which may have been freed and reused
      if (s.pairs.get(me.fp).key == me.key)
        s.upd(p, { ...me, pc: if (op == "get") "GV" else if (op == "add") "AS"
                              else if (VALIDATE_WORD) "HW" else "HX" })
      else
        // not this key: but the block may have been freed and reused since
        // the slot was read, so the slot must still hold the same entry
        s.upd(p, if (CHECK_MISMATCH) { ...me, pc: "SV" }
                 else { ...me, pc: "SC", i: me.i + 1 })
    else if (pc == "SV") {
      val x = s.slots.get(sl)
      if (x.st == "L" and x.pair == me.fp and x.tok == me.ft)
        s.upd(p, { ...me, pc: "SC", i: me.i + 1 })
      else
        s.upd(p, { ...me, pc: "B0" })
    }

    // ---- hit ----------------------------------------------------------
    else if (pc == "GV")
      s.upd(p, { ...me, pc: "GS", rv: s.pairs.get(me.fp).v })
    else if (pc == "GS" or pc == "AS") {
      val x = s.slots.get(sl)
      if (x.st == "L" and x.pair == me.fp and x.tok == me.ft)
        if (VALIDATE_WORD) s.upd(p, { ...me, pc: "HW" })
        else s.upd(p, { ...me, pc: "HX" })
      else
        s.upd(p, { ...me, pc: "B0" })
    }
    else if (pc == "HW")
      if (s.words.get(bk) == me.w) s.upd(p, { ...me, pc: "HX" })
      else s.upd(p, { ...me, pc: "B0" })
    else if (pc == "HX")
      if (op == "get")
        s.finish(p, me, "value")
      else if (op == "add")
        s.freePair(me.mine).finish(p, me, "exists")
      else {
        val x = s.slots.get(sl)
        val same = x.st == "L" and x.pair == me.fp and x.tok == me.ft
        if (not(same))
          s.upd(p, { ...me, pc: "B0" })
        else if (op == "put")
          // replace: linearises here
          { ...s, spec: s.spec.set(me.key, s.pairs.get(me.mine).v) }
            .setSlot(sl, { pair: me.mine, tok: me.mtok, st: "L", hk: me.key })
            .upd(p, { ...me, pc: "PF" })
        else
          // remove: linearises here
          { ...s, spec: s.spec.set(me.key, 0) }
            .setSlot(sl, { ...x, st: "D" })
            .upd(p, { ...me, pc: "RF" })
      }
    else if (pc == "PF")
      s.freePair(me.fp).finish(p, me, "ok")
    else if (pc == "RF")
      s.freePair(me.fp).upd(p, { ...me, pc: "RC" })
    else if (pc == "RC") {
      // clear the bit, unless the bucket has been frozen for growth
      val w = s.words.get(bk)
      if (w.frozen) s.upd(p, { ...me, pc: "RE" })
      else s.setWord(bk, { ...w, bits: w.bits.exclude(Set(me.i)), ver: w.ver + 1 })
            .upd(p, { ...me, pc: "RE" })
    }
    else if (pc == "RE") {
      val x = s.slots.get(sl)
      val s1 = if (x.st == "D" and x.pair == me.fp and x.tok == me.ft and
                   not(s.words.get(bk).frozen))
                 s.setSlot(sl, emptied(x.tok)) else s
      s1.finish(p, me, "ok")
    }

    // ---- miss ---------------------------------------------------------
    else if (pc == "NM")
      if (op == "get" or op == "remove")
        if (s.words.get(bk) == me.w) s.finish(p, me, "absent")
        else s.upd(p, { ...me, pc: "B0" })
      else {
        // claim an empty, unpublished slot
        val free = SLOTS.filter(j => not(me.w.bits.contains(j)) and
                                     s.slots.get(sk(me.c, bidx(me.c, me.key), j)).st == "E")
        val j = minOf(free, -1)
        if (j < 0)
          s.upd(p, { ...me, pc: "G0" })
        else
          s.setSlot(sk(me.c, bidx(me.c, me.key), j),
                    { pair: me.mine, tok: me.mtok, st: "L", hk: me.key })
           .upd(p, { ...me, pc: "PB", i: j })
      }
    else if (pc == "PB")
      // publish: linearises here
      if (s.words.get(bk) == me.w)
        { ...s, spec: s.spec.set(me.key, s.pairs.get(me.mine).v) }
          .setWord(bk, { ...me.w, bits: me.w.bits.union(Set(me.i)), ver: me.w.ver + 1 })
          .finish(p, me, "ok")
      else
        s.upd(p, { ...me, pc: "WD" })
    else if (pc == "WD") {
      // withdraw the claim
      val x = s.slots.get(sl)
      val s1 = if (x.pair == me.mine and x.tok == me.mtok) s.setSlot(sl, emptied(x.tok)) else s
      s1.upd(p, { ...me, pc: "B0" })
    }

    // ---- bucket full: grow --------------------------------------------
    else if (pc == "G0")
      s.upd(p, { ...me, pc: "G1", gc: s.cur })
    else if (pc == "G1")
      if (s.prev > me.gc)
        s.upd(p, { ...me, pc: "G0" })
      else if (s.prev < me.gc)
        // a growth is in progress: help it finish
        s.upd(p, migrate(me, s.prev, 0, true, "S0"))
      else if (me.gc + 1 >= TABLES and EVICT)
        // E2: make room in this bucket, as it was read before the scan
        s.upd(p, { ...me, pc: "EV3", emem: false, et: me.c, eb: bidx(me.c, me.key),
                   ew: me.w, ei: 0, vi: -1 })
      else if (me.gc + 1 >= TABLES)
        s.freePair(me.mine).finish(p, me, "nomem")
      else
        s.upd(p, { ...me, pc: "G2" })
    else if (pc == "G2") {
      val s1 = if (s.cur == me.gc) { ...s, cur: me.gc + 1 } else s
      s1.upd(p, migrate(me, me.gc, 0, true, "S0"))
    }

    // ---- eviction -----------------------------------------------------
    else if (pc == "EV0")
      if (me.etry > 1 or me.en >= nb(s.cur))
        // nothing to evict
        s.finish(p, me, "nomem")
      else
        s.upd(p, { ...me, pc: "EVh", et: s.cur })
    else if (pc == "EVh")
      { ...s, hand: s.hand + 1 }
        .upd(p, { ...me, pc: "EV1", eb: s.hand % nb(me.et), en: me.en + 1 })
    else if (pc == "EV1")
      if (s.prev > me.et)
        s.upd(p, { ...me, pc: "EV0" })
      else if (s.prev < me.et and HELP_FIRST)
        s.upd(p, migrate(me, s.prev, me.eb % nb(s.prev), false, "EV2"))
      else
        s.upd(p, { ...me, pc: "EV2" })
    else if (pc == "EV2") {
      val w = s.words.get(wk(me.et, me.eb))
      if (w.frozen) s.upd(p, { ...me, pc: "EV0" })
      else s.upd(p, { ...me, pc: "EV3", ew: w, ei: 0, vi: -1 })
    }
    else if (pc == "EV3") {
      val j = nextIn(me.ew.bits, me.ei)
      if (j >= CAP)
        s.upd(p, { ...me, pc: "EV4" })
      else {
        val x = s.slots.get(sk(me.et, me.eb, j))
        if (x.st == "L" and (me.vi < 0 or x.tok < me.vt))
          s.upd(p, { ...me, ei: j + 1, vi: j, vp: x.pair, vt: x.tok })
        else
          s.upd(p, { ...me, ei: j + 1 })
      }
    }
    else if (pc == "EV4")
      // E3: the bucket must not have changed while its slots were read
      if (EVICT_VALIDATE and s.words.get(wk(me.et, me.eb)) != me.ew)
        s.upd(p, if (me.emem) { ...me, pc: "EV0" } else { ...me, pc: "B0" })
      else if (me.vi < 0)
        if (me.emem) s.upd(p, { ...me, pc: "EV0" })
        else s.freePair(me.mine).finish(p, me, "nomem")
      else
        s.upd(p, { ...me, pc: "EV5" })
    else if (pc == "EV5") {
      val vs = sk(me.et, me.eb, me.vi)
      val x = s.slots.get(vs)
      if (x.st == "L" and x.pair == me.vp and x.tok == me.vt)
        // the entry is evicted: linearises here
        { ...s, spec: s.spec.set(x.hk, 0), evicted: s.evicted + 1 }
          .setSlot(vs, { ...x, st: "D" })
          .upd(p, { ...me, pc: if (me.emem) "EV7" else "EV6" })
      else
        s.upd(p, if (me.emem) { ...me, pc: "EV0", etry: me.etry + 1 } else { ...me, pc: "B0" })
    }
    else if (pc == "EV6")
      s.freePair(me.vp).upd(p, { ...me, pc: "EV7" })
    else if (pc == "EV7") {
      val k = wk(me.et, me.eb)
      val w = s.words.get(k)
      if (w.frozen) s.upd(p, { ...me, pc: "EV8" })
      else s.setWord(k, { ...w, bits: w.bits.exclude(Set(me.vi)), ver: w.ver + 1 })
            .upd(p, { ...me, pc: "EV8" })
    }
    else if (pc == "EV8") {
      val vs = sk(me.et, me.eb, me.vi)
      val x = s.slots.get(vs)
      val s1 = if (x.st == "D" and x.pair == me.vp and x.tok == me.vt and
                   not(s.words.get(wk(me.et, me.eb)).frozen))
                 s.setSlot(vs, emptied(x.tok)) else s
      if (me.emem)
        // the evictor owns the pair: fill it for its own entry
        { ...s1, tok: s1.tok + 1,
          pairs: s1.pairs.set(me.vp, { key: me.key, v: valueOf(p, me.opi), free: false }) }
          .flt(s1.pairs.get(me.vp).free, "evicted pair was free")
          .upd(p, { ...me, pc: "S0", mine: me.vp, mtok: s1.tok })
      else
        s1.upd(p, { ...me, pc: "B0" })
    }

    // ---- scan ---------------------------------------------------------
    // S1  Walk buckets in cursor order; a bucket of the current table is read
    //     only after its old bucket has been migrated (R6).
    // S2  Copy the pair, then re-read the slot: the pair may have been freed
    //     and reused.  A key outside the filter is trusted only then (R4b).
    // S3  Re-read the bucket word before returning (R3).
    else if (pc == "Q0")
      s.upd(p, { ...me, pc: "Q1", c: s.cur })
    else if (pc == "Q1")
      if (s.prev > me.c)
        s.upd(p, { ...me, pc: "Q0" })
      else if (s.prev < me.c and HELP_FIRST)
        s.upd(p, migrate(me, s.prev, scanBucket(s.prev, me.sr), false, "Q2"))
      else
        s.upd(p, { ...me, pc: "Q2" })
    else if (pc == "Q2") {
      val w = s.words.get(wk(me.c, scanBucket(me.c, me.sr)))
      if (w.frozen) s.upd(p, { ...me, pc: "Q0" })
      else s.upd(p, { ...me, pc: "Q3", w: w })
    }
    else if (pc == "Q3") {
      val j = nextIn(me.w.bits, me.i)
      if (j >= CAP) {
        // bucket done: on to the next position
        val r = scanNext(me.c, me.sr)
        if (r >= 2^SB) s.finishScan(p, me)
        else s.upd(p, { ...me, pc: "Q0", sr: r, i: 0 })
      } else {
        val x = s.slots.get(sk(me.c, scanBucket(me.c, me.sr), j))
        if (x.st == "L") s.upd(p, { ...me, pc: "Q4", i: j, fp: x.pair, ft: x.tok })
        else if (x.st == "F") s.upd(p, { ...me, pc: "Q0", i: j })
        else s.upd(p, { ...me, i: j + 1 })
      }
    }
    else if (pc == "Q4")
      // copy key and value from the pair block, which may have been reused
      s.upd(p, { ...me, pc: "Q5", pk: s.pairs.get(me.fp).key, rv: s.pairs.get(me.fp).v })
    else if (pc == "Q5") {
      val x = s.slots.get(sk(me.c, scanBucket(me.c, me.sr), me.i))
      if (not(scanned(me.key, me.pk)) and not(CHECK_MISMATCH))
        // R4b off: a key outside the filter is trusted at once
        s.upd(p, { ...me, pc: "Q3", i: me.i + 1 })
      else if (not(SCAN_VALIDATE) or (x.st == "L" and x.pair == me.fp and x.tok == me.ft))
        s.upd(p, { ...me, pc: "Q6" })
      else
        s.upd(p, { ...me, pc: "Q3" })       // the slot changed: read it again
    }
    else if (pc == "Q6")
      if (not(scanned(me.key, me.pk)))
        s.upd(p, { ...me, pc: "Q3", i: me.i + 1 })
      else if (VALIDATE_WORD and s.words.get(wk(me.c, scanBucket(me.c, me.sr))) != me.w)
        s.upd(p, { ...me, pc: "Q2" })       // R3: read the word again, same slot
      else {
        // returned
        val ok = me.sseen.keys().contains(me.pk) and me.sseen.get(me.pk).contains(me.rv)
        { ...s, sdups: if (me.sret.contains(me.pk)) s.sdups + 1 else s.sdups }
          .flt(not(ok), "scan returned a value the key never had during the scan")
          .upd(p, { ...me, pc: "Q3", i: me.i + 1, sret: me.sret.union(Set(me.pk)) })
      }

    // ---- migrate bucket (mt, mb) --------------------------------------
    else if (pc == "M0") {
      val w = s.words.get(ok)
      if (w.done)
        s.upd(p, { ...me, pc: "MN" })
      else {
        val fw = if (w.frozen) w else { ...w, frozen: true, ver: w.ver + 1 }
        s.setWord(ok, fw).upd(p, { ...me, pc: "M1", mw: fw, mi: 0 })
      }
    }
    else if (pc == "M1") {
      val j = nextIn(me.mw.bits, me.mi)
      if (j >= CAP)
        s.upd(p, { ...me, pc: "M9" })
      else {
        val k = sk(me.mt, me.mb, j)
        val x = s.slots.get(k)
        val fx = if (x.st == "L" and FREEZE_SLOTS) { ...x, st: "F" } else x
        if (fx.st == "F" or fx.st == "L")
          s.setSlot(k, fx)
           .upd(p, { ...me, pc: "C1", mi: j, mp: fx.pair, mtk: fx.tok, mhk: fx.hk,
                     wrote: false })
        else
          s.upd(p, { ...me, mi: j + 1 })
      }
    }
    else if (pc == "C1")
      if (READ_THEN_DONE)
        s.upd(p, { ...me, pc: "C2", dw: s.words.get(dk) })
      else if (s.words.get(ok).done)
        s.upd(p, { ...me, pc: "CX" })
      else
        s.upd(p, { ...me, pc: "C2" })
    else if (pc == "C2") {
      val stop = READ_THEN_DONE and s.words.get(ok).done
      val dw = if (READ_THEN_DONE) me.dw else s.words.get(dk)
      if (stop)
        s.upd(p, { ...me, pc: "CX" })
      else if (dw.bits.contains(me.mi))
        s.upd(p, { ...me, pc: "M1", mi: me.mi + 1, dw: dw })
      else
        s.upd(p, { ...me, pc: "C4", dw: dw })
    }
    else if (pc == "C4") {
      val x = s.slots.get(dsl)
      if (x == EMPTY)       // R5e: never used
        s.setSlot(dsl, { pair: me.mp, tok: me.mtk, st: "L", hk: me.mhk })
         .upd(p, { ...me, pc: "C5", wrote: true })
      else
        s.upd(p, { ...me, pc: "C5" })
    }
    else if (pc == "C5")
      if (s.words.get(dk) == me.dw)
        s.setWord(dk, { ...me.dw, bits: me.dw.bits.union(Set(me.mi)), ver: me.dw.ver + 1 })
         .upd(p, { ...me, pc: "M1", mi: me.mi + 1, wrote: false })
      else
        s.upd(p, { ...me, pc: "C1" })
    else if (pc == "CX")
      // the old bucket is done: stop.  Without R5e (the C before 0.21.7) take
      // back a slot this helper wrote that was never published
      if (me.wrote and not(KEEP_TOKEN)) s.upd(p, { ...me, pc: "CY", dw: s.words.get(dk) })
      else s.upd(p, { ...me, pc: "MN" })
    else if (pc == "CY") {
      val x = s.slots.get(dsl)
      val s1 = if (not(me.dw.bits.contains(me.mi)) and
                   x.st == "L" and x.pair == me.mp and x.tok == me.mtk)
                 s.setSlot(dsl, EMPTY) else s
      s1.upd(p, { ...me, pc: "MN", wrote: false })
    }
    else if (pc == "M9")
      s.setWord(ok, { ...s.words.get(ok), done: true }).upd(p, { ...me, pc: "MN" })
    else if (pc == "MN")
      if (me.mall and me.mb + 1 < nb(me.mt))
        s.upd(p, { ...me, pc: "M0", mb: me.mb + 1, mi: 0 })
      else if (me.mall)
        s.upd(p, { ...me, pc: "MP" })
      else
        s.upd(p, { ...me, pc: me.ret })
    else if (pc == "MP") {
      val s1 = if (s.prev == me.mt) { ...s, prev: me.mt + 1 } else s
      s1.upd(p, { ...me, pc: me.ret })
    }
    else s
  }

  // after every step, each call in progress notes the current spec(key)
  pure def observe(s: State): State =
    { ...s, procs: s.procs.keys().mapBy(q => {
        val m = s.procs.get(q)
        if (m.pc == "idle" or m.pc == "end") m
        else if (m.scanning)
          { ...m, seen: m.seen.union(Set(s.spec.get(m.key))),
                  sabs: m.sabs.union(KEYS.filter(x => s.spec.get(x) == 0)),
                  sseen: m.sseen.keys().mapBy(x => m.sseen.get(x).union(Set(s.spec.get(x)))) }
        else { ...m, seen: m.seen.union(Set(s.spec.get(m.key))) } }) }

  var s: State

  pure val N0 = length(INIT)

  action init = {
    s' = {
      cur: 0,
      prev: 0,
      words: ALL_WK.mapBy(k =>
        if (k == wk(0, 0)) { ...W0, bits: 0.to(N0 - 1), ver: N0 } else W0),
      slots: ALL_SK.mapBy(k =>
        if (k < N0) { pair: k, tok: k + 1, st: "L", hk: INIT[k] } else EMPTY),
      pairs: ALL_PAIRS.mapBy(q =>
        if (q < N0) { key: INIT[q], v: 50 + q, free: false }
        else { key: -1, v: 0, free: true }),
      tok: N0 + 1,
      hand: 0,
      evicted: 0,
      refused: 0,
      scans: 0,
      scanGrew: false,
      sdups: 0,
      spec: KEYS.mapBy(k => {
        val at = 0.to(N0 - 1).filter(q => INIT[q] == k)
        if (at == Set()) 0 else 50 + minOf(at, 0) }),
      procs: PIDS.mapBy(p => IDLE),
      faults: Set(),
    }
  }

  val quiescent = PIDS.forall(p => s.procs.get(p).pc == "end")

  action step = any {
    {
      nondet p = oneOf(PIDS)
      all {
        canStep(s, p),
        s' = observe(advance(s, p)),
      }
    },
    all { quiescent, s' = s },
  }

  // ---- properties -----------------------------------------------------

  // buckets a lookup may still need: the current table, and buckets of the
  // table being retired that have not been fully copied
  val visibleBuckets: Set[(int, int)] =
    0.to(nb(s.cur) - 1).map(b => (s.cur, b)).union(
      if (s.prev < s.cur)
        0.to(nb(s.prev) - 1).filter(b => not(s.words.get(wk(s.prev, b)).done))
          .map(b => (s.prev, b))
      else Set())

  // published entries that are alive
  val entries: Set[Slot] =
    visibleBuckets.map(tb =>
      s.words.get(wk(tb._1, tb._2)).bits
        .map(i => s.slots.get(sk(tb._1, tb._2, i)))
        .filter(x => x.st == "L" or x.st == "F")).flatten()

  val noFault = s.faults == Set()

  // no visible entry refers to a freed or reused pair
  val noDangling = entries.forall(x =>
    and { not(s.pairs.get(x.pair).free), s.pairs.get(x.pair).key == x.hk })

  // the visible entries are exactly the ghost map
  val matchesSpec = KEYS.forall(k => {
    val vals = entries.filter(x => x.hk == k).map(x => s.pairs.get(x.pair).v)
    vals == (if (s.spec.get(k) == 0) Set() else Set(s.spec.get(k))) })

  // a key is published in at most one slot of the current table
  val uniqueKeys = KEYS.forall(k =>
    0.to(nb(s.cur) - 1).map(b =>
      s.words.get(wk(s.cur, b)).bits
        .filter(i => { val x = s.slots.get(sk(s.cur, b, i))
                       x.st == "L" and x.hk == k })
        .map(i => (b, i))).flatten().size() <= 1)

  // at quiescence: every allocated pair is referenced, and the current
  // table holds no claimed-but-unpublished or dead slot
  val noLeak = quiescent implies and {
    ALL_PAIRS.filter(q => not(s.pairs.get(q).free)) == entries.map(x => x.pair),
    0.to(nb(s.cur) - 1).forall(b => SLOTS.forall(i => {
      val x = s.slots.get(sk(s.cur, b, i))
      val pub = s.words.get(wk(s.cur, b)).bits.contains(i)
      if (pub) x.st == "L" else x.st == "E" })),
  }

  // Witnesses, expected to be VIOLATED: they show the interesting states
  // are reachable (growth runs to completion; every call returns).
  val neverGrown = not(quiescent and s.prev == TABLES - 1 and TABLES > 1)
  val neverQuiet = not(quiescent)
  // a late helper is about to write a slot that has been copied to, removed
  // and emptied since it looked
  val neverLate = PIDS.forall(p => {
    val m = s.procs.get(p)
    val x = s.slots.get(sk(m.mt + 1, bidx(m.mt + 1, m.mhk), m.mi))
    not(m.pc == "C4" and x.st == "E" and x.tok != 0) })
  // without R5e: a late helper takes back a slot it wrote after the bucket was done
  val neverWithdrawn = PIDS.forall(p => {
    val m = s.procs.get(p)
    val x = s.slots.get(sk(m.mt + 1, bidx(m.mt + 1, m.mhk), m.mi))
    not(m.pc == "CY" and not(m.dw.bits.contains(m.mi)) and
        x.st == "L" and x.pair == m.mp and x.tok == m.mtk) })

  // expected to be VIOLATED where eviction is possible
  val neverEvicted = s.evicted == 0
  // expected to be VIOLATED where a refusal for lack of a pair is possible
  val neverRefused = s.refused == 0
  // expected to be VIOLATED in the scan configurations
  val neverScanned = s.scans == 0
  val neverScanGrew = not(s.scanGrew)
  val neverScanDup = s.sdups == 0

  val safety = and { noFault, noDangling, matchesSpec, uniqueKeys, noLeak }
}

// ---------------------------------------------------------------------
// Configurations.  CAP = 2 and INIT = [0, 1] fill the single bucket of
// table 0, so adding key 2 forces growth to table 1 (keys 0 and 2 go to
// bucket 0, key 1 to bucket 1).
// ---------------------------------------------------------------------

// no growth: one bucket, churn on one key with slot reuse
module map_churn {
  import shared_map(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// two adders of the same key and a remover
module map_add_add {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 0 }], [{ op: "add", key: 0 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// growth against a reader
module map_grow_get {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "get", key: 0 }, { op: "get", key: 2 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// growth against a replace of a key being moved
module map_grow_put {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "put", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// growth against a remove of a key being moved
module map_grow_remove {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "remove", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// two growers, so migration is helped
module map_grow_grow {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// two helpers and a remover of a moved key
module map_grow_3 {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }],
               [{ op: "remove", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a helper that stops for a while (the get), while the key it is moving is
// moved by the other, and two removes of it have both read its slot
module map_grow_late {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }, { op: "remove", key: 0 }], [{ op: "remove", key: 0 }],
               [{ op: "get", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// the same with a replace in place of the second remove
module map_grow_late_put {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }, { op: "remove", key: 0 }], [{ op: "put", key: 0 }],
               [{ op: "get", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// two helpers and a replace of a moved key
module map_grow_3put {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }],
               [{ op: "put", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 5, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// two successive growths (1 -> 2 -> 4 buckets) with one slot per bucket
module map_grow_twice {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 1 }, { op: "add", key: 2 }],
               [{ op: "put", key: 0 }, { op: "get", key: 0 }]],
    CAP = 1, TABLES = 3, PAIRS = 4, INIT = [0],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// no table left to grow into
module map_nomem {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }, { op: "get", key: 1 }]],
    CAP = 2, TABLES = 1, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a map that refuses when full: no pair left until a remove frees one,
// while a put and a get of the removed key run
module map_fail_mem {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "remove", key: 1 }, { op: "get", key: 2 }],
               [{ op: "put", key: 1 }, { op: "get", key: 1 }]],
    CAP = 3, TABLES = 1, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// ---------------------------------------------------------------------
// Each rule removed in turn.  These are expected to FAIL `safety`.
// ---------------------------------------------------------------------

// R5b off: a replace or remove on the old table after its entry was copied
module map_no_freeze_put {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "put", key: 0 }, { op: "get", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = false, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// R5c order reversed: a slow helper can bring back a removed key
module map_done_first {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }],
               [{ op: "remove", key: 0 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = false, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// R5e off, the protocol of the C before 0.21.7: a late helper writes back an
// entry that was removed, and a second remove or a replace of it succeeds
module map_forget_token {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }, { op: "remove", key: 0 }], [{ op: "remove", key: 0 }],
               [{ op: "get", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = false).*
}
module map_forget_token_put {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }, { op: "remove", key: 0 }], [{ op: "put", key: 0 }],
               [{ op: "get", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = false).*
}

// R3 off: acting on a slot that was recycled and claimed but not published
module map_no_validate {
  import shared_map(
    SCRIPTS = [[{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 0 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = false, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// R6 off: working in the new table before the old bucket has been moved
module map_no_help {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }],
               [{ op: "get", key: 0 }, { op: "get", key: 2 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = false, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a replace frees a pair that an add of a different key then reuses, while
// a get of the first key is comparing keys
module map_reuse {
  import shared_map(
    SCRIPTS = [[{ op: "put", key: 0 }], [{ op: "add", key: 1 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// R4b off: a false "not this key" from a reused block
module map_no_mismatch_check {
  import shared_map(
    SCRIPTS = [[{ op: "put", key: 0 }], [{ op: "add", key: 1 }],
               [{ op: "get", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true,
    CHECK_MISMATCH = false, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// ---------------------------------------------------------------------
// Eviction
// ---------------------------------------------------------------------

// E1: no pair left; an add evicts while a get and a remove use the victims
module map_evict_mem {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "get", key: 0 }, { op: "get", key: 2 }],
               [{ op: "remove", key: 1 }]],
    CAP = 3, TABLES = 1, PAIRS = 2, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true,
    EVICT = true, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// E1: two adds evict at once, and may choose the same victim
module map_evict_two {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 3 }], [{ op: "get", key: 0 }]],
    CAP = 3, TABLES = 1, PAIRS = 2, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true,
    EVICT = true, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// E1 against an insert that is claiming a slot: a remove frees a pair, an add claims with it, another add must evict
module map_evict_claim {
  import shared_map(
    SCRIPTS = [[{ op: "remove", key: 0 }], [{ op: "add", key: 2 }], [{ op: "add", key: 3 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true,
    EVICT = true, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// E2: the bucket is full and there is no table to grow into
module map_evict_bucket {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "put", key: 0 }], [{ op: "get", key: 1 }]],
    CAP = 2, TABLES = 1, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true,
    EVICT = true, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// E1 while the index grows: the evictor scans buckets that are being migrated
module map_evict_grow {
  import shared_map(
    SCRIPTS = [[{ op: "add", key: 2 }], [{ op: "add", key: 4 }], [{ op: "get", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true,
    EVICT = true, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// E3 off
module map_evict_no_validate {
  import shared_map(
    SCRIPTS = [[{ op: "remove", key: 0 }], [{ op: "add", key: 2 }], [{ op: "add", key: 3 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true,
    EVICT = true, EVICT_VALIDATE = false, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// ---------------------------------------------------------------------
// Scan (S1 to S3).  A scan must return every key present throughout it,
// and only values a key had during it; duplicates are allowed.
// ---------------------------------------------------------------------

// a scan across growth, while a replace runs on a key that moves
module map_scan_grow {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 0 }], [{ op: "add", key: 2 }, { op: "put", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a scan across two growths (1 -> 2 -> 4 buckets) with one slot per bucket
module map_scan_grow_twice {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 0 }], [{ op: "add", key: 1 }, { op: "add", key: 2 }]],
    CAP = 1, TABLES = 3, PAIRS = 4, INIT = [0],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a scan against remove + add of one key and a replace of another
module map_scan_churn {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 0 }], [{ op: "remove", key: 0 }, { op: "add", key: 0 }],
               [{ op: "put", key: 1 }]],
    CAP = 2, TABLES = 1, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a slot emptied and claimed, not yet published, while the scan reads it
module map_scan_claim {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 0 }], [{ op: "remove", key: 0 }], [{ op: "add", key: 2 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a filtered scan: the pair of the key it wants is replaced, freed and
// reused for a key outside the filter
module map_scan_reuse {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 1 }], [{ op: "put", key: 1 }], [{ op: "add", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// a key the scan has returned moves past the cursor when the index grows,
// so it may be returned twice
module map_scan_dup {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 0 }], [{ op: "add", key: 2 }]],
    CAP = 2, TABLES = 2, PAIRS = 3, INIT = [1, 0],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// Each scan rule removed.  These are expected to FAIL `safety`.

// S2 off: the copied pair is not confirmed against the slot
module map_scan_no_validate {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 1 }], [{ op: "put", key: 1 }], [{ op: "add", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = false, KEEP_TOKEN = true).*
}

// R4b off in the scan: a key outside the filter is trusted at once
module map_scan_no_mismatch_check {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 1 }], [{ op: "put", key: 1 }], [{ op: "add", key: 0 }]],
    CAP = 2, TABLES = 1, PAIRS = 2, INIT = [1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = true, CHECK_MISMATCH = false, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// S3 (R3) off: an unpublished claim is returned
module map_scan_no_word_check {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 0 }], [{ op: "remove", key: 0 }], [{ op: "add", key: 2 }]],
    CAP = 2, TABLES = 1, PAIRS = 3, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = false, HELP_FIRST = true, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

// S1 (R6) off: a bucket of the new table is read before its old bucket moved
module map_scan_no_help {
  import shared_map(
    SCRIPTS = [[{ op: "scan", key: 0 }], [{ op: "add", key: 2 }, { op: "put", key: 1 }]],
    CAP = 2, TABLES = 2, PAIRS = 4, INIT = [0, 1],
    FREEZE_SLOTS = true, READ_THEN_DONE = true, VALIDATE_WORD = true, HELP_FIRST = false, CHECK_MISMATCH = true, EVICT = false, EVICT_VALIDATE = true, SCAN_VALIDATE = true, KEEP_TOKEN = true).*
}

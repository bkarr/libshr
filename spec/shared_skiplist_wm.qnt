// -*- mode: Bluespec; -*-
//
// The proposed skiplist protocol (see shared_skiplist.qnt, rules S1 to S7)
// under an ARM-like weak memory model.
//
// shared_skiplist.qnt is sequentially consistent: a read returns the latest
// value and a link, two words, is read in one step.  Here
//
//   - every word is a separate location: a node's token, key prefix and
//     count, the two words of its value word (pair + dead bit, token), the
//     two words of each link (successor slot + mark bit, stamp), and the
//     key and the value in each pair.  A double word is read by two loads, low word
//     then high word, and can be torn
//   - a load may return an older value, within the limits of ARMv8
//
// Memory model: the view-based model of weak_mem.qnt and shared_map_wm.qnt
// (Promising-ARM style, without promises).  Memory keeps every write with a
// global timestamp.  A thread has
//
//     vrNew     lower bound on every later load
//     vRel      timestamp of its latest release store
//     coh[x]    the newest write to x it has seen or made
//
//   - a plain load of x with bound B = max( view of the address, vrNew,
//     coh[x] ) returns the last write to x at or before B, or any later one.
//     It does not raise vrNew.
//   - an ORDERED load does the same and then raises vrNew to what it read,
//     so every later load is at least as new.  In C this is ALOAD
//     (__atomic_load_n( p, __ATOMIC_ACQUIRE ), LDAR on ARM, a plain MOV on
//     x86), or ORDER_READS() before a plain load.
//   - CAS, DWCAS and the atomic decrement read the latest write and are
//     acquire + release, as the macros in src/shared_int.h are
//   - a load whose address came from an earlier load is not older than that
//     load (address dependency): curr's words are read at least at the view
//     of the link that named curr, and pred's at the view of the link that
//     named pred
//
// PLAIN names the read sites that use plain loads; every other site is
// ordered.  PLAIN = Set() is the proposal: every load of skiplist state is
// an ordered load, and a link is two ordered loads, low word then high
// word, with no re-read.
//
//     link    a search reading pred's link and curr's link
//     node    a search reading curr's token and key prefix
//     valid   the S3 re-reads: pred's link (both words) and pred's token
//     own     an inserter reading its own node's level 0 link (S5)
//     vword   reading the found node's value word, the V2 token re-read,
//             and get's V3 re-read of the value word
//     copy    get copying the value block
//     help    V4: reading a dead node's link and token before marking it
//     pkey    K1: a search with equal prefixes reading curr's value word,
//             the key in its pair, and the value word again
//     pool    a pop (POOLS = "stack") reading the head's top and counter
//             and the top's next, as lookup_freed_data does
//     pool_or the same loads plain, with ORDER_READS() after the two words
//             of the head and before the next: the next is then at least
//             as new as both
//
// Stores:
//
//   - reusing a node is a run of plain stores in this order: token, key,
//     value word, count, then each link.  Each double word is written high
//     word (token or stamp) first, then low word (STORE_HI_FIRST).  A reader
//     reads the low word first, so if it sees a new low word it sees the
//     new high word too.  Written low word first, get's V3 re-read can pair
//     the new low word with the old token: if the node and its value block
//     were both reused, the new value word's low word has the same bits as
//     the old one, the re-read matches, and the get returns the new key's
//     value (found by TLC in wsl_recycle_get).  The links are covered by the
//     token re-read of S3 either way; they follow the same order so that
//     the rule is one rule.  They are made in
//     one model step but with increasing timestamps, so a reader can see
//     any prefix of them.  So are the stores of an inserter that points its
//     still private node at its successors (A1), and filling a value
//     block before it is published.
//   - put's replace and remove's death are DWCAS on the value word.
//   - publishing a node, unlinking, and marking are DWCAS; the stamp of
//     every link write comes from ID_CNTR (an atomic add), modelled by the
//     global counter `tok`
//   - an inserter setting the successor of one of its own upper links, and
//     a remover marking a level, are DWCAS retry loops in the C; each is one
//     atomic step here, which is how such a loop behaves when it succeeds
//
// Full fences (FENCES).  S5 is a store-buffering pattern: the inserter
// links an upper level, then reads its own level 0 mark; the remover marks
// level 0, then its cleanup search reads the links into the node.  If both
// reads return the old value, the inserter skips its cleanup, the remover's
// search does not see the late link, and the node is freed while still
// linked.  An acquire-release CAS followed by an acquire load does not
// forbid this in C11, nor in this model; a full fence on each side does.
//
//     ins   between the inserter's last link CAS and its mark check (S5)
//     rem   between the remover's level 0 mark and its cleanup search
//
// Assumption, as in shared_map_wm.qnt: when a call starts, the thread's view
// is current (its loads are not older than the start of the call).
//
// Not modelled: the node pools (allocation and freeing are a ghost set, as
// the allocator is in shared_map_wm.qnt; split_alloc.qnt and data_alloc.qnt
// cover the allocators), promises (a thread's stores take effect in program
// order, no load buffering), the compiler.  The switches of
// shared_skiplist.qnt are gone; every rule is on.

// Configurations are in shared_skiplist_wm_configs.qnt and the variants
// expected to fail in shared_skiplist_wm_variants.qnt.

module shared_skiplist_wm {

  const SCRIPTS: List[List[{ op: str, key: int, h: int }]]
  const MAXH: int
  const HEIGHTS: List[int]
  const INIT: List[int]
  const PLAIN: Set[str]   // read sites that use plain loads
  const KMAX: int         // model bound: most writes one load may choose between, less 1
  const FENCES: Set[str]  // full fences: "ins" before S5's mark check, "rem" after the removal
  const BLOCKS: int       // value blocks; block i holds node i's initial value
  const STORE_HI_FIRST: bool  // reuse writes each double word's high word first
  const PDIV: int         // a key's prefix is key / PDIV (1: every key its own prefix)
  const EVICT: str        // "none", "low" or "high": eviction (E1, E2 of shared_skiplist.qnt)
  const CRASHABLE: Set[int]   // processes that may die at any point inside a call; such
                              // a process writes a reused node one field per step, so
                              // it can die part way through
  const POOLS: str        // "ghost" or "stack": node pools, as in shared_skiplist.qnt
  const POOL_GEN: bool    // the pop's DWCAS compares the counter too
  const ALIAS: str        // "none"; "link" or "vword": the allocator words are level 0's
                          // link or the value word

  type Write = { ts: int, v: int }

  type Proc = {
    pc: str,
    opi: int,
    key: int,
    n: int,             // node being inserted or removed, and its token
    ntok: int,
    sret: str,
    tgt: int,           // node a cleanup search looks for (S7), or NIL
    l: int,
    pred: int,
    ptok: int,
    pv: int,            // view of the link that named pred
    wlo: int,           // pred's link as read
    whi: int,
    curr: int,
    cv: int,            // view of the link that named curr
    ct: int,            // curr's token and key as read
    ck: int,
    cwlo: int,          // curr's link as read, and the view of its low word
    cwhi: int,
    cwv: int,
    preds: List[int],
    pwlo: List[int],
    pwhi: List[int],
    succs: List[int],
    fn: int,
    ftok: int,
    fk: int,
    fnv: int,           // view of the link that named fn
    fcwlo: int,
    fcwhi: int,
    ul: int,
    mb: int,            // value block of this add or put
    kwlo: int,          // curr's value word as read for its key (K1), and its view
    kwhi: int,
    kwv: int,
    rvlo: int,          // fn's value word as read, and the view of its low word
    rvhi: int,
    rvv: int,
    hl: int,            // helping (V4): level, link as read, where to go after
    hlo: int,
    hhi: int,
    hret: str,
    rv: int,
    seen: Set[int],
    vrNew: int,
    vRel: int,
    coh: int -> int,
    md: str,            // "" for the call's own key, "evict" or "scan"
    sk: int,            // the key a search seeks
    dret: str,          // where a remove's cleanup goes after: D4, or VR for an eviction
    fpn: int,           // level 0 pred of the last search, its token and view
    fpt: int,
    fpv: int,
    shi: int,           // a scan's high key, the last key it returned, the key copied
    last: int,
    rk: int,
    rset: Set[int],     // ghosts: keys a scan returned, keys present throughout it,
    always: Set[int],   // values each key had during it, end keys seen while evicting
    sseen: int -> Set[int],
    ends: Set[int],
    pend: List[(int, int)],  // stores of a node's reuse still to do, then go to pret
    pret: str,
    nh: int,            // popping a node (POOLS = "stack"): its height, the head as
    nlo: int,           // read (top and the view of that load, counter), top's next,
    nlv: int,           // and where to go after ("alloc" or "put")
    nhi: int,
    nnx: int,
    nret: str,
    hold: int,          // a node an eviction freed and kept for this call (E2)
  }

  type State = {
    mem: int -> List[Write],
    clock: int,
    free: int -> bool,      // allocator state of each pool node (not shared memory)
    bfree: int -> bool,     // and of each value block
    tok: int,               // ID_CNTR: tokens and stamps
    spec: int -> int,
    procs: int -> Proc,
    faults: Set[str],
  }

  pure val NIL = -1
  pure val INF = 1000
  pure val POOLN = length(HEIGHTS)
  pure val HEAD = POOLN
  pure val PIDS = 0.to(length(SCRIPTS) - 1)
  pure val POOL = 0.to(POOLN - 1)
  pure val NODES = 0.to(POOLN)
  pure val LEVELS = 0.to(MAXH - 1)
  pure val N0 = length(INIT)
  pure val KEYS =
    PIDS.fold(INIT.foldl(Set(), (a, k) => a.union(Set(k))),
              (a, p) => SCRIPTS[p].foldl(a, (x, o) => x.union(Set(o.key))))

  pure def ht(x: int): int = if (x == HEAD) MAXH else HEIGHTS[x]

  // ---- locations ----
  pure def TOK(x: int): int = 100 + x * 20
  pure def KEY(x: int): int = 101 + x * 20                      // key prefix
  pure def VB(x: int): int = 102 + x * 20                       // value block + dead
  pure def VT(x: int): int = 103 + x * 20                       // value token
  pure def CNT(x: int): int = 104 + x * 20
  pure def LS(x: int, l: int): int = 105 + x * 20 + 2 * l     // successor + mark
  pure def LG(x: int, l: int): int = LS(x, l) + 1              // stamp
  pure def BLK(b: int): int = 600 + b                           // a pair's value
  pure def BKEY(b: int): int = 800 + b                          // a pair's key
  // a free node's allocator words: next (encoded as a link) and counter
  pure def FNX(x: int): int =
    if (ALIAS == "link") LS(x, 0) else if (ALIAS == "vword") VB(x) else 117 + x * 20
  pure def FCN(x: int): int =
    if (ALIAS == "link") LG(x, 0) else if (ALIAS == "vword") VT(x) else 118 + x * 20
  pure def FHD(h: int): int = 900 + 2 * h                       // pool head: top, counter
  pure def FHC(h: int): int = 901 + 2 * h
  pure val HTS = 1.to(MAXH)
  pure def pfx(k: int): int = k / PDIV
  pure val BLKS = 0.to(BLOCKS - 1)
  pure val NOLOC = -1

  pure val LOCS: Set[int] =
    NODES.map(x => Set(TOK(x), KEY(x), VB(x), VT(x), CNT(x))
                     .union(LEVELS.map(l => Set(LS(x, l), LG(x, l))).flatten())).flatten()
      .union(BLKS.map(b => BLK(b))).union(BLKS.map(b => BKEY(b)))
      .union(POOL.map(x => Set(FNX(x), FCN(x))).flatten())
      .union(HTS.map(h => Set(FHD(h), FHC(h))).flatten())

  // ---- encoding of a link's low word: (successor + 1) * 2 + mark ----
  pure def enc(succ: int, mk: bool): int = (succ + 1) * 2 + (if (mk) 1 else 0)
  pure def succOf(lo: int): int = lo / 2 - 1
  pure def markOf(lo: int): bool = lo % 2 == 1
  pure def unmarked(lo: int): int = enc(succOf(lo), false)

  pure def max2(a: int, b: int): int = if (a > b) a else b
  pure def minOf(xs: Set[int], dflt: int): int =
    if (xs == Set()) dflt else xs.fold(INF, (a, x) => if (x < a) x else a)
  pure def rep(n: int, x: a): List[a] = range(0, n).foldl(List(), (acc, i) => acc.append(x))
  pure def okNode(x: int): bool = x >= 0 and x <= POOLN

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def latest(s: State, x: int): Write = {
    val h = s.mem.get(x)
    h[h.length() - 1]
  }
  pure def now(s: State, x: int): int = latest(s, x).v

  // a read of the latest value inside a read-then-CAS loop that ends
  // without a CAS (the level is already marked): the load or failed CAS that
  // saw it is acquire, so the thread's view includes that write
  pure def acq(me: Proc, x: int, s: State): Proc =
    { ...me, vrNew: max2(me.vrNew, latest(s, x).ts) }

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
    if (pc == "F1") (LS(me.pred, me.l), me.pv, "link")
    else if (pc == "F1h") (LG(me.pred, me.l), me.pv, "link")
    else if (pc == "F2" and me.curr != NIL and okNode(me.curr)) (TOK(me.curr), me.cv, "node")
    else if (pc == "F3") (KEY(me.curr), me.cv, "node")
    else if (pc == "F4") (LS(me.curr, me.l), me.cv, "link")
    else if (pc == "F4h") (LG(me.curr, me.l), me.cv, "link")
    else if (pc == "F5") (LS(me.pred, me.l), me.pv, "valid")
    else if (pc == "F5h") (LG(me.pred, me.l), me.pv, "valid")
    else if (pc == "F6") (TOK(me.pred), me.pv, "valid")
    else if (pc == "A6") (LS(me.n, 0), 0, "own")
    else if (pc == "K2" or pc == "G5") (VB(me.fn), me.fnv, "vword")
    else if (pc == "K2h" or pc == "G5h") (VT(me.fn), me.fnv, "vword")
    else if (pc == "K3") (TOK(me.fn), me.fnv, "vword")
    else if (pc == "G4") (BLK(succOf(me.rvlo)), me.rvv, "copy")
    else if (pc == "G4k") (BKEY(succOf(me.rvlo)), me.rvv, "copy")
    else if (pc == "FK1" or pc == "FK3") (VB(me.curr), me.cv, "pkey")
    else if (pc == "FK1h" or pc == "FK3h") (VT(me.curr), me.cv, "pkey")
    else if (pc == "FK2" and succOf(me.kwlo) >= 0) (BKEY(succOf(me.kwlo)), me.kwv, "pkey")
    else if (pc == "H1") (LS(me.fn, me.hl), me.fnv, "help")
    else if (pc == "H1h") (LG(me.fn, me.hl), me.fnv, "help")
    else if (pc == "H2") (TOK(me.fn), me.fnv, "help")
    else if (pc == "N1") (FHD(me.nh), 0, poolSite)
    else if (pc == "N1h") (FHC(me.nh), 0, poolSite)
    else if (pc == "N2") (FNX(succOf(me.nlo)), me.nlv, poolSite)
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

  // a run of plain stores, in order, from timestamp s.clock
  pure def plainStores(s: State, me: Proc, ws: List[(int, int)]): { s: State, me: Proc } =
    ws.foldl({ s: s, me: me }, (a, w) => {
      val ts = a.s.clock
      { s: { ...wr(a.s, w._1, w._2, ts), clock: ts + 1 },
        me: { ...a.me, coh: a.me.coh.set(w._1, ts) } } })

  // DWCAS on link l of x, acquire + release: if both words are as expected,
  // write (newLo, a new stamp)
  pure def dwcasAt(s: State, me: Proc, lo: int, hi: int, expLo: int, expHi: int,
                   newLo: int, newHi: int): { ok: bool, s: State, me: Proc } = {
    val a = latest(s, lo)
    val b = latest(s, hi)
    val acq = max2(max2(me.vrNew, me.vRel), max2(a.ts, b.ts))
    val ts = s.clock
    if (a.v == expLo and b.v == expHi)
      { ok: true,
        s: { ...wr(wr(s, lo, newLo, ts), hi, newHi, ts), clock: ts + 1 },
        me: { ...me, vrNew: acq, vRel: ts, coh: me.coh.set(lo, ts).set(hi, ts) } }
    else
      { ok: false, s: s, me: { ...me, vrNew: acq } }
  }

  pure def dwcas(s: State, me: Proc, x: int, l: int, expLo: int, expHi: int, newLo: int)
      : { ok: bool, s: State, me: Proc } = {
    val r = dwcasAt(s, me, LS(x, l), LG(x, l), expLo, expHi, newLo, s.tok)
    if (r.ok) { ...r, s: { ...r.s, tok: s.tok + 1 } } else r
  }

  pure def freeBlock(s: State, b: int): State =
    { ...s, bfree: s.bfree.set(b, true) }.flt(s.bfree.get(b), "double free of a block")

  // V4: help mark node fn, then search again and go to ret
  pure def help(me: Proc, ret: str): Proc =
    { ...me, pc: "HN", hl: ht(me.fn) - 1, hret: ret }

  // a read-then-DWCAS loop on link l of x that succeeds: it writes newLo
  // with a new stamp over the latest value
  pure def rmwLink(s: State, me: Proc, x: int, l: int, newLo: int)
      : { s: State, me: Proc } = {
    val r = dwcas(s, me, x, l, now(s, LS(x, l)), now(s, LG(x, l)), newLo)
    { s: r.s, me: r.me }
  }

  // atomic decrement of node x's count (S6), acquire + release; the last
  // share frees the node
  pure def decr(s: State, me: Proc, x: int): { s: State, me: Proc, last: bool } = {
    val old = latest(s, CNT(x))
    val ts = s.clock
    { s: { ...wr(s, CNT(x), old.v - 1, ts), clock: ts + 1 },
      me: { ...me, vrNew: max2(max2(me.vrNew, me.vRel), old.ts), vRel: ts,
            coh: me.coh.set(CNT(x), ts) },
      last: old.v == 1 }
  }

  pure def release(s: State, me: Proc, x: int): { s: State, me: Proc } = {
    val d = decr(s, me, x)
    // K2: the node's pair goes with it (read before a push can overwrite it)
    if (d.last) { s: freeBlock(freeNode(d.s, x), succOf(now(s, VB(x)))), me: d.me }
    else { s: d.s, me: d.me }
  }

  pure def freeNode(s: State, x: int): State =
    { ...(if (POOLS == "stack") pushNode(s, x) else s), free: s.free.set(x, true) }
      .flt(s.free.get(x), "double free")

  // ---- node pools (POOLS = "stack") ----
  pure val poolSite = if (PLAIN.contains("pool_or")) "pool_or" else "pool"

  pure def okPool(x: int): bool = x == NIL or POOL.contains(x)

  // push node x on the stack of its height: store its next and counter,
  // then DWCAS the head.  One step: a push that loses the DWCAS only stores
  // to the same free node again.  The pushing thread's views are not
  // advanced, which allows it more behaviours, not fewer.
  pure def pushNode(s: State, x: int): State = {
    val h = HEIGHTS[x]
    val top = now(s, FHD(h))
    val c = now(s, FHC(h))
    val ts = s.clock
    { ...wr(wr(wr(wr(s, FNX(x), top, ts), FCN(x), c, ts), FHD(h), enc(x, false), ts + 1),
             FHC(h), c + 1, ts + 1),
      clock: ts + 2 }
  }

  // the free nodes of height h from the head, by the latest writes; ok is
  // false on a cycle or a next that is not a pool node
  pure def poolWalk(s: State, h: int): { out: List[int], at: int, ok: bool } =
    range(0, POOLN + 1).foldl({ out: List(), at: succOf(now(s, FHD(h))), ok: true }, (a, i) =>
      if (a.at == NIL or not(a.ok)) a
      else if (not(POOL.contains(a.at)) or a.out.indices().exists(j => a.out[j] == a.at))
        { ...a, ok: false }
      else { out: a.out.append(a.at), at: succOf(now(s, FNX(a.at))), ok: true })

  // a full fence (DMB ISH on ARM, MFENCE or any locked instruction on x86):
  // every later load is at least as new as the thread's own latest write
  pure def fence(me: Proc, side: str): Proc =
    if (FENCES.contains(side)) { ...me, vrNew: max2(me.vrNew, me.vRel) } else me

  pure def stopped(pc: str): bool = pc == "end" or pc == "crashed"
  pure def canStep(s: State, p: int): bool = not(stopped(s.procs.get(p).pc))

  pure val IDLE0: Proc = {
    pc: "idle", opi: 0, key: -1, n: NIL, ntok: 0, sret: "", tgt: NIL, l: 0,
    pred: HEAD, ptok: 0, pv: 0, wlo: 0, whi: 0, curr: NIL, cv: 0,
    ct: 0, ck: 0, cwlo: 0, cwhi: 0, cwv: 0,
    preds: rep(MAXH, HEAD), pwlo: rep(MAXH, 0), pwhi: rep(MAXH, 0), succs: rep(MAXH, NIL),
    fn: NIL, ftok: 0, fk: INF, fnv: 0, fcwlo: 0, fcwhi: 0, ul: 0,
    mb: NIL, kwlo: 0, kwhi: 0, kwv: 0, rvlo: 0, rvhi: 0, rvv: 0, hl: 0, hlo: 0, hhi: 0, hret: "", rv: 0, seen: Set(),
    vrNew: 0, vRel: 0, coh: Map(),
    md: "", sk: 0, dret: "D4", fpn: HEAD, fpt: 0, fpv: 0, shi: 0, last: -INF, rk: 0,
    rset: Set(), always: Set(), sseen: Map(), ends: Set(), pend: [], pret: "",
    nh: 0, nlo: 0, nlv: 0, nhi: 0, nnx: NIL, nret: "", hold: NIL,
  }

  // registers of an idle thread; its views are kept across calls
  pure def idleOf(me: Proc, opi: int): Proc =
    { ...IDLE0, opi: opi, vrNew: me.vrNew, vRel: me.vRel, coh: me.coh }

  pure def clearSearch(me: Proc): Proc =
    { ...me, pred: HEAD, ptok: 0, pv: 0, wlo: 0, whi: 0, curr: NIL, cv: 0,
      ct: 0, ck: 0, cwlo: 0, cwhi: 0, cwv: 0, kwlo: 0, kwhi: 0, kwv: 0 }

  pure def search(me: Proc, ret: str): Proc = { ...me, pc: "F0", sret: ret, tgt: NIL }
  pure def cleanup(me: Proc, ret: str): Proc = { ...me, pc: "F0", sret: ret, tgt: me.n }

  pure def finish(s0: State, p: int, me: Proc, res: str): State = {
    val seen = me.seen.union(Set(s0.spec.get(me.key)))
    // a node an eviction kept (E2) and the call did not use goes back
    val s = if (me.hold != NIL) freeNode(s0, me.hold) else s0
    s.flt(res == "absent" and not(seen.contains(0)), "reported absent, never absent")
     .flt(res == "exists" and seen.forall(x => x == 0), "reported exists, never present")
     .flt(res == "value" and not(seen.contains(me.rv)), "returned a value the key never had")
     .flt(res == "scan" and not(me.always.subseteq(me.rset)), "a scan missed a key present throughout")
     .upd(p, idleOf(me, me.opi + 1))
  }

  // a free node of height h (POOLS = "ghost")
  pure def pickNode(s: State, h: int): int = {
    val want = minOf(POOL.filter(q => s.free.get(q) and HEIGHTS[q] == h), NIL)
    // E2: with eviction, any height will do
    if (want != NIL or EVICT == "none") want
    else minOf(POOL.filter(q => s.free.get(q)), NIL)
  }

  // a node of height h for the add or put of me: the node an eviction kept
  // (E2), else one from the pool; then search ("alloc") or link it ("put")
  pure def needNode(s: State, p: int, me: Proc, h: int, ret: str): State =
    if (me.hold != NIL) gotNode(s, p, { ...me, hold: NIL }, me.hold, ret)
    else if (POOLS == "stack") s.upd(p, { ...me, pc: "N1", nh: h, nret: ret })
    else {
      val x = pickNode(s, h)
      if (x != NIL) gotNode(s, p, me, x, ret) else short(s, p, me, "out of nodes")
    }

  pure def gotNode(s: State, p: int, me: Proc, x: int, ret: str): State = {
    val r = newNode(s, p, me, x, me.key, me.mb)
    if (ret == "alloc") r.s.upd(p, storing(search({ ...r.me, md: "" }, "A1")))
    else r.s.upd(p, storing({ ...r.me, pc: "A1" }))
  }

  // reuse free node x for key k with value block b: plain stores, token
  // first; sets n and ntok.  The allocator words are left alone.
  pure def newNode(s: State, p: int, me: Proc, x: int, k: int, b: int)
      : { x: int, s: State, me: Proc } = {
    {
      val t = s.tok
      // each double word high word first (STORE_HI_FIRST)
      val links = range(0, MAXH).foldl(List(), (a, l) =>
        if (STORE_HI_FIRST) a.append((LG(x, l), t)).append((LS(x, l), enc(NIL, false)))
        else a.append((LS(x, l), enc(NIL, false))).append((LG(x, l), t)))
      val vword = if (STORE_HI_FIRST) [(VT(x), t), (VB(x), enc(b, false))]
                  else [(VB(x), enc(b, false)), (VT(x), t)]
      val ws = [(TOK(x), t), (KEY(x), pfx(k))].concat(vword).concat([(CNT(x), 2)]).concat(links)
      val s1 = { ...s, tok: t + 1, free: s.free.set(x, false) }
      if (CRASHABLE.contains(p))
        { x: x, s: s1, me: { ...me, n: x, ntok: t, pend: ws } }   // one store per step (NW)
      else {
        val r = plainStores(s1, me, ws)
        { x: x, s: r.s, me: { ...r.me, n: x, ntok: t } }
      }
    }
  }

  // go on to me.pc after the reuse stores still pending, if any
  pure def storing(me: Proc): Proc =
    if (me.pend == []) me else { ...me, pret: me.pc, pc: "NW" }

  // ---- eviction ----
  pure val LOWKEY = -INF + 1
  pure val HIGHKEY = INF - 1

  // the key at the evicted end of spec, NIL if spec is empty (ghost)
  pure def endNow(s: State): int = {
    val ks = KEYS.filter(k => s.spec.get(k) != 0)
    if (ks == Set()) NIL
    else if (EVICT == "high") ks.fold(-INF, (a, k) => if (k > a) k else a)
    else minOf(ks, NIL)
  }

  pure def startEvict(s: State, me: Proc): Proc =
    search({ ...me, md: "evict", sk: if (EVICT == "high") HIGHKEY else LOWKEY,
                    ends: Set(endNow(s)) }, "V1")

  // end the call without storing: give back the unpublished node and pair
  pure def giveUp(s: State, p: int, me: Proc, res: str): State = {
    val s1 = if (me.n != NIL) freeNode(s, me.n) else s
    val s2 = if (me.mb != NIL) freeBlock(s1, me.mb) else s1
    finish(s2, p, { ...me, n: NIL, mb: NIL }, res)
  }

  // out of nodes or pairs: evict once (E2), else SH_ERR_NOMEM
  pure def short(s: State, p: int, me: Proc, what: str): State =
    if (EVICT == "none") s.flt(true, what).upd(p, { ...me, pc: "end" })
    else if (me.ends != Set()) giveUp(s, p, me, "nomem")
    else s.upd(p, startEvict(s, me))

  // allocate what an add or put still needs (a pair, filled by plain
  // stores, then for an add a node), then search
  pure def alloc(s: State, p: int, me: Proc): State = {
    val o = SCRIPTS[p][me.opi]
    val bk = if (me.mb != NIL) me.mb else minOf(BLKS.filter(b => s.bfree.get(b)), NIL)
    val rb = if (me.mb != NIL or bk == NIL) { s: s, me: me }
             else plainStores({ ...s, bfree: s.bfree.set(bk, false) }, { ...me, mb: bk },
                              [(BKEY(bk), o.key), (BLK(bk), valueOf(p, me.opi))])
    if (bk == NIL) short(s, p, me, "out of blocks")
    else if (o.op == "put") rb.s.upd(p, search(rb.me, "P1"))
    else needNode(rb.s, p, rb.me, o.h, "alloc")
  }

  // one atomic step of thread p; k selects which admissible write a load reads
  pure def advance(s: State, p: int, k: int): State = {
    val me0 = s.procs.get(p)
    val pc = me0.pc
    val ld = loadOf(me0)
    val isLoad = ld._1 != NOLOC
    val cs = if (isLoad) cands(s, me0, ld._1, ld._2) else []
    val w = if (isLoad) cs[k] else { ts: 0, v: 0 }
    val v = w.v
    val vw = max2(max2(ld._2, me0.vrNew), w.ts)      // view the value was read at
    val me = if (not(isLoad)) me0
             else if (PLAIN.contains(ld._3))
               { ...me0, coh: me0.coh.set(ld._1, max2(me0.coh.get(ld._1), vw)) }
             else { ...me0, vrNew: vw }
    val s0 = s.flt(isLoad and cs.length() > KMAX + 1, "model bound KMAX is too small")
    val script = SCRIPTS[p]

    if (pc == "idle")
      if (me.opi >= length(script))
        s.upd(p, { ...me, pc: "end" })
      else {
        val o = script[me.opi]
        // the call starts with a current view
        val base = { ...me, key: o.key, sk: o.key, seen: Set(s.spec.get(o.key)),
                     vrNew: max2(me.vrNew, s.clock - 1) }
        if (o.op == "add" or o.op == "put")
          alloc(s, p, base)
        else if (o.op == "scan") {
          val inr = KEYS.filter(k => k >= o.key and k <= o.h)
          s.upd(p, search({ ...base, md: "scan", shi: o.h,
                            always: inr.filter(k => s.spec.get(k) != 0),
                            sseen: inr.mapBy(k => Set(s.spec.get(k))) }, "S1"))
        } else
          s.upd(p, search(base, if (o.op == "get") "G1" else "D1"))
      }

    // ---- search (S3, S4) ----------------------------------------------
    else if (pc == "F0")
      s.upd(p, clearSearch({ ...me, pc: "F1", l: MAXH - 1,
                             preds: IDLE0.preds, pwlo: IDLE0.pwlo, pwhi: IDLE0.pwhi,
                             succs: IDLE0.succs, fn: NIL, ftok: 0, fk: INF, fnv: 0,
                             fcwlo: 0, fcwhi: 0 }))
    else if (pc == "F1")
      if (markOf(v)) s0.upd(p, { ...me, pc: "F0" })   // pred is being removed
      else s0.upd(p, { ...me, pc: "F1h", wlo: v, curr: succOf(v), cv: vw })
    else if (pc == "F1h")
      s0.upd(p, { ...me, pc: "F2", whi: v })
    else if (pc == "F2")
      if (me.curr == NIL)
        s.upd(p, { ...me, pc: "F5", ct: 0, ck: INF, cwlo: enc(NIL, false), cwhi: 0 })
      else if (not(okNode(me.curr)))
        s.flt(true, "followed a link to no node").upd(p, { ...me, pc: "end" })
      else
        s0.upd(p, { ...me, pc: "F3", ct: v })
    else if (pc == "F3")
      // the prefix decides unless it is equal (then K1)
      if (v != pfx(me.sk)) s0.upd(p, { ...me, pc: "F4", ck: v * PDIV })
      else s0.upd(p, { ...me, pc: "FK1" })
    else if (pc == "FK1")
      s0.upd(p, { ...me, pc: "FK1h", kwlo: v, kwv: vw })
    else if (pc == "FK1h")
      s0.upd(p, { ...me, pc: "FK2", kwhi: v })
    else if (pc == "FK2")
      if (succOf(me.kwlo) < 0)
        s.flt(true, "read the pair of a node never used").upd(p, { ...me, pc: "end" })
      else
        s0.upd(p, { ...me, pc: "FK3", ck: v })
    else if (pc == "FK3")
      s0.upd(p, if (v == me.kwlo) { ...me, pc: "FK3h" } else { ...me, pc: "FK1" })
    else if (pc == "FK3h")
      s0.upd(p, if (v == me.kwhi) { ...me, pc: "F4" } else { ...me, pc: "FK1" })
    else if (pc == "F4")
      s0.upd(p, { ...me, pc: "F4h", cwlo: v, cwv: vw })
    else if (pc == "F4h")
      s0.upd(p, { ...me, pc: "F5", cwhi: v })
    else if (pc == "F5")
      s0.upd(p, { ...me, pc: if (v == me.wlo) "F5h" else "F0" })
    else if (pc == "F5h")
      s0.upd(p, { ...me, pc: if (v == me.whi) "F6" else "F0" })
    else if (pc == "F6")
      if (v != me.ptok)
        s0.upd(p, { ...me, pc: "F0" })
      else if (me.curr == NIL)
        s0.upd(p, { ...me, pc: "FD" })
      else if (markOf(me.cwlo))
        s0.upd(p, { ...me, pc: "FU" })
      else if (me.ck < me.sk or (me.tgt != NIL and me.ck == me.sk and me.curr != me.tgt))
        s0.upd(p, { ...me, pc: "F2", pred: me.curr, ptok: me.ct, pv: me.cv,
                    wlo: me.cwlo, whi: me.cwhi, curr: succOf(me.cwlo), cv: me.cwv })
      else
        s0.upd(p, { ...me, pc: "FD" })
    else if (pc == "FU") {
      // curr is marked at this level: unlink it from pred
      val nlo = enc(succOf(me.cwlo), false)
      val r = dwcas(s, me, me.pred, me.l, unmarked(me.wlo), me.whi, nlo)
      if (r.ok)
        r.s.upd(p, { ...r.me, pc: "F2", wlo: nlo, whi: s.tok,
                     curr: succOf(me.cwlo), cv: me.cwv })
      else
        r.s.upd(p, { ...r.me, pc: "F0" })
    }
    else if (pc == "FD") {
      val m2 = { ...me, preds: me.preds.replaceAt(me.l, me.pred),
                        pwlo: me.pwlo.replaceAt(me.l, me.wlo),
                        pwhi: me.pwhi.replaceAt(me.l, me.whi),
                        succs: me.succs.replaceAt(me.l, me.curr) }
      if (me.l == 0)
        s.upd(p, clearSearch({ ...m2, pc: me.sret, l: 0,
                               fpn: me.pred, fpt: me.ptok, fpv: me.pv,
                               fn: me.curr, ftok: me.ct, fk: me.ck, fnv: me.cv,
                               fcwlo: me.cwlo, fcwhi: me.cwhi }))
      else
        s.upd(p, { ...m2, pc: "F1", l: me.l - 1 })
    }

    // ---- get ----------------------------------------------------------
    else if (pc == "G1")
      if (me.fk == me.key) s.upd(p, { ...me, pc: "K2" })
      else finish(s, p, me, "absent")
    else if (pc == "G4")
      s0.upd(p, { ...me, pc: if (me.md == "scan") "G4k" else "G5", rv: v })   // copy (V3)
    else if (pc == "G4k")
      s0.upd(p, { ...me, pc: "G5", rk: v })               // a scan copies the key too
    else if (pc == "G5")
      s0.upd(p, if (v == me.rvlo) { ...me, pc: "G5h" }
                else search(me, if (me.md == "scan") "S1" else "G1"))
    else if (pc == "G5h")
      if (v != me.rvhi) s0.upd(p, search(me, if (me.md == "scan") "S1" else "G1"))
      else if (me.md != "scan") finish(s0, p, me, "value")
      else if (me.rk > me.shi) finish(s0, p, me, "scan")
      else {
        val k = me.rk
        val ok = me.sseen.keys().contains(k)
        val vs = if (ok) me.sseen.get(k).union(Set(s.spec.get(k))) else Set()
        s0.flt(not(ok) or k <= me.last or k < me.key, "a scan returned a key twice, out of order or out of range")
          .flt(not(vs.contains(me.rv)), "a scan returned a value the key never had")
          .upd(p, { ...me, pc: "S6", last: k, rset: me.rset.union(Set(k)), sk: k + 1 })
      }

    // ---- a node with the key was found: its value word (V1, V2) --------
    else if (pc == "K2")
      s0.upd(p, { ...me, pc: "K2h", rvlo: v, rvv: vw })
    else if (pc == "K2h")
      s0.upd(p, { ...me, pc: "K3", rvhi: v })
    else if (pc == "K3") {
      val op = SCRIPTS[p][me.opi].op
      val again = if (me.md == "evict") "V1" else if (me.md == "scan") "S1"
                  else if (op == "get") "G1" else if (op == "put") "P1"
                  else if (op == "remove") "D1" else "A1"
      if (v != me.ftok)
        s0.upd(p, search(me, again))                  // reused (V2)
      else if (me.md == "evict")
        if (markOf(me.rvlo)) s0.upd(p, help(me, "V1"))   // dead: help, then again
        else s0.upd(p, { ...me, pc: "V4" })
      else if (me.md == "scan")
        if (markOf(me.rvlo)) s0.upd(p, { ...me, pc: "S6" })   // dead: skip it
        else s0.upd(p, { ...me, pc: "G4" })
      else if (markOf(me.rvlo))
        if (op == "get" or op == "remove") finish(s0, p, me, "absent")
        else s0.upd(p, help(me, again))               // add, put: V4
      else if (op == "get")
        s0.upd(p, { ...me, pc: "G4" })
      else if (op == "add")
        finish(freeBlock(freeNode(s0, me.n), me.mb), p, me, "exists")
      else if (op == "put")
        s0.upd(p, { ...me, pc: "P4" })
      else
        s0.upd(p, { ...me, pc: "KD" })
    }

    // ---- put ----------------------------------------------------------
    else if (pc == "P1")
      if (me.fk == me.key)
        s.upd(p, { ...me, pc: "K2" })
      else needNode(s, p, me, SCRIPTS[p][me.opi].h, "put")
    else if (pc == "P4") {
      // replace: one DWCAS on the value word with a new token, then free
      // the old block
      val r = dwcasAt(s, me, VB(me.fn), VT(me.fn), me.rvlo, me.rvhi, enc(me.mb, false), s.tok)
      if (r.ok)
        finish({ ...freeBlock(r.s, succOf(me.rvlo)), tok: s.tok + 1,
                 spec: r.s.spec.set(me.key, valueOf(p, me.opi)) }, p, r.me, "ok")
      else
        r.s.upd(p, search(r.me, "P1"))
    }

    // ---- helping (V4): mark the levels of a dead node ------------------
    else if (pc == "HN")
      s.upd(p, if (me.hl < 0) search(me, me.hret) else { ...me, pc: "H1" })
    else if (pc == "H1")
      s0.upd(p, { ...me, pc: "H1h", hlo: v })
    else if (pc == "H1h")
      s0.upd(p, { ...me, pc: "H2", hhi: v })
    else if (pc == "H2")
      if (v != me.ftok) s0.upd(p, search(me, me.hret))
      else if (markOf(me.hlo)) s0.upd(p, { ...me, pc: "HN", hl: me.hl - 1 })
      else s0.upd(p, { ...me, pc: "H3" })
    else if (pc == "H3") {
      val r = dwcas(s, me, me.fn, me.hl, me.hlo, me.hhi, enc(succOf(me.hlo), true))
      r.s.upd(p, { ...r.me, pc: "HN", hl: if (r.ok) me.hl - 1 else me.hl })
    }

    // ---- add (S5) -----------------------------------------------------
    else if (pc == "A1")
      if (me.fk == me.key)
        if (SCRIPTS[p][me.opi].op == "put")
          // lost the insert to another: free the unpublished node, replace
          freeNode(s, me.n).upd(p, { ...me, pc: "K2", n: NIL })
        else
          s.upd(p, { ...me, pc: "K2" })
      else {
        // the node is not yet reachable: point each level at its successor
        val t = s.tok
        val ws = range(0, ht(me.n)).foldl(List(), (a, l) =>
          a.append((LS(me.n, l), enc(me.succs[l], false))).append((LG(me.n, l), t + l)))
        val r = plainStores({ ...s, tok: t + ht(me.n) }, me, ws)
        r.s.upd(p, { ...r.me, pc: "A2" })
      }
    else if (pc == "A2") {
      val r = dwcas(s, me, me.preds[0], 0, unmarked(me.pwlo[0]), me.pwhi[0], enc(me.n, false))
      if (r.ok)
        { ...r.s, spec: r.s.spec.set(me.key, valueOf(p, me.opi)) }
          .upd(p, { ...r.me, pc: "A3", ul: 1 })
      else
        r.s.upd(p, search(r.me, "A1"))
    }
    else if (pc == "A3")
      if (me.ul >= ht(me.n))
        s.upd(p, { ...me, pc: "AF" })
      else if (markOf(now(s, LS(me.n, me.ul))))
        s.upd(p, { ...acq(me, LS(me.n, me.ul), s), pc: "AF" })   // being removed: stop
      else {
        val r = rmwLink(s, me, me.n, me.ul, enc(me.succs[me.ul], false))
        r.s.upd(p, { ...r.me, pc: "A4" })
      }
    else if (pc == "A4") {
      val r = dwcas(s, me, me.preds[me.ul], me.ul, unmarked(me.pwlo[me.ul]), me.pwhi[me.ul],
                    enc(me.n, false))
      if (r.ok) r.s.upd(p, { ...r.me, pc: "A3", ul: me.ul + 1 })
      else r.s.upd(p, search(r.me, "A5"))
    }
    else if (pc == "A5")
      if (me.fn == me.n and me.ftok == me.ntok)
        s.upd(p, { ...me, pc: "A3" })
      else
        s.upd(p, { ...me, pc: "AF" })                  // removed meanwhile
    else if (pc == "AF")
      s.upd(p, { ...fence(me, "ins"), pc: "A6" })
    else if (pc == "A6")
      if (markOf(v)) s0.upd(p, cleanup(me, "A7"))
      else s0.upd(p, { ...me, pc: "A7" })
    else if (pc == "A7") {
      val r = release(s, me, me.n)
      finish(r.s, p, r.me, "ok")
    }

    // ---- remove (S2) --------------------------------------------------
    else if (pc == "D1")
      if (me.fk != me.key) finish(s, p, me, "absent")
      else s.upd(p, { ...me, pc: "K2" })
    else if (pc == "KD") {
      // V1: the removal is one DWCAS setting the dead bit
      val r = dwcasAt(s, me, VB(me.fn), VT(me.fn), me.rvlo, me.rvhi,
                      enc(succOf(me.rvlo), true), me.rvhi)
      if (r.ok)
        { ...r.s, spec: r.s.spec.set(me.key, 0) }       // the pair is freed with the node (K2)
          .upd(p, { ...r.me, pc: "DM", n: me.fn, ntok: me.ftok, ul: ht(me.fn) - 1 })
      else
        r.s.upd(p, search(r.me, "D1"))
    }
    else if (pc == "DM")
      // the node is dead and this remover holds a share: mark every level,
      // top down, then fence and clean up
      if (me.ul < 0)
        s.upd(p, cleanup(fence(me, "rem"), me.dret))
      else {
        val x = now(s, LS(me.n, me.ul))
        if (markOf(x)) s.upd(p, { ...acq(me, LS(me.n, me.ul), s), ul: me.ul - 1 })
        else {
          val r = rmwLink(s, me, me.n, me.ul, enc(succOf(x), true))
          r.s.upd(p, { ...r.me, ul: me.ul - 1 })
        }
      }

    // ---- scan --------------------------------------------------------
    else if (pc == "S1")
      // the search stopped at the first node at or past sk; its key may be
      // known only by prefix, so the range is checked again on the copy
      if (me.fn == NIL or me.fk > me.shi) finish(s, p, me, "scan")
      else s.upd(p, { ...me, pc: "K2" })
    else if (pc == "S6")
      // go on from this node as pred; a restart begins again from the head
      // seeking a key above the last one returned (R1)
      s.upd(p, { ...me, pc: "F1", l: 0, pred: me.fn, ptok: me.ftok, pv: me.fnv,
                 sk: if (me.fk + 1 > me.sk) me.fk + 1 else me.sk, sret: "S1", tgt: NIL })

    // ---- eviction (E1, E2) -------------------------------------------
    else if (pc == "V1") {
      val hi = EVICT == "high"
      val x = if (hi) me.fpn else me.fn
      if (x == NIL or x == HEAD) giveUp(s, p, me, "nomem")
      else s.upd(p, { ...me, pc: "K2", fn: x, ftok: if (hi) me.fpt else me.ftok,
                                         fnv: if (hi) me.fpv else me.fnv })
    }
    else if (pc == "V4") {
      // as KD: one DWCAS sets the dead flag
      val r = dwcasAt(s, me, VB(me.fn), VT(me.fn), me.rvlo, me.rvhi,
                      enc(succOf(me.rvlo), true), me.rvhi)
      if (r.ok) {
        val vk = now(s, BKEY(succOf(me.rvlo)))        // ghost: the victim's key
        val ends = me.ends.union(Set(endNow(s)))
        { ...r.s, spec: r.s.spec.set(vk, 0) }
          .flt(not(ends.contains(vk)), "evicted a key that was never at the end")
          .upd(p, { ...r.me, pc: "DM", n: me.fn, ntok: me.ftok, ul: ht(me.fn) - 1,
                    sk: vk, dret: "VR", ends: ends })
      } else
        r.s.upd(p, search(r.me, "V1"))
    }
    else if (pc == "VR") {
      // give up the victim's share; what that frees is taken at once (E2)
      val x = me.n
      val d = decr(s, me, x)
      if (POOLS == "stack" and d.last)
        // the last share: keep the node, not push it; its pair is freed (K2)
        alloc(freeBlock(d.s, succOf(now(s, VB(x)))), p,
              { ...d.me, n: NIL, ntok: 0, md: "", sk: me.key, dret: "D4", hold: x })
      else {
        val r = release(s, me, x)
        alloc(r.s, p, { ...r.me, n: NIL, ntok: 0, md: "", sk: me.key, dret: "D4" })
      }
    }

    // ---- pop a node from the pool of height nh (POOLS = "stack") ----
    else if (pc == "N1")
      if (succOf(v) == NIL) short(s0, p, me, "out of nodes")
      else s0.upd(p, { ...me, pc: "N1h", nlo: v, nlv: vw })
    else if (pc == "N1h")
      // pool_or: ORDER_READS() here, after both words of the head
      s0.upd(p, { ...me, pc: "N2", nhi: v,
                  vrNew: if (poolSite == "pool_or") max2(me.vrNew, max2(me.nlv, vw)) else me.vrNew })
    else if (pc == "N2") {
      val nx = succOf(v)
      s0.flt(not(okPool(nx)), "a free node's next is not a pool node")
        .upd(p, { ...me, pc: "N3", nnx: if (okPool(nx)) nx else NIL })
    }
    else if (pc == "N3") {
      val expHi = if (POOL_GEN) me.nhi else now(s, FHC(me.nh))
      val r = dwcasAt(s, me, FHD(me.nh), FHC(me.nh), me.nlo, expHi, enc(me.nnx, false), expHi + 1)
      val x = succOf(me.nlo)
      if (r.ok)
        gotNode({ ...r.s, free: r.s.free.set(x, false) }.flt(not(s.free.get(x)), "popped a node in use"),
                p, r.me, x, me.nret)
      else r.s.upd(p, { ...r.me, pc: "N1" })
    }
    else if (pc == "NW") {
      // one plain store of a node's reuse (crashable processes only)
      val r = plainStores(s, me, [me.pend[0]])
      val rest = me.pend.slice(1, me.pend.length())
      r.s.upd(p, { ...r.me, pend: rest, pc: if (rest == []) me.pret else "NW" })
    }
    else if (pc == "D4") {
      val r = release(s, me, me.n)
      finish(r.s, p, r.me, "ok")
    }

    else s.flt(true, "bad pc")
  }

  pure def observe(s: State): State =
    { ...s, procs: s.procs.keys().mapBy(q => {
        val m = s.procs.get(q)
        if (m.pc == "idle" or stopped(m.pc)) m
        else { ...m, seen: m.seen.union(Set(s.spec.get(m.key))),
                     ends: if (m.ends != Set()) m.ends.union(Set(endNow(s))) else m.ends,
                     always: m.always.filter(k => s.spec.get(k) != 0),
                     sseen: m.sseen.keys().mapBy(k => m.sseen.get(k).union(Set(s.spec.get(k)))) } }) }

  var s: State

  // next initial node after i (-1 = head) present at level l
  pure def nextInit(i: int, l: int): int =
    minOf(0.to(N0 - 1).filter(j => j > i and HEIGHTS[j] > l), NIL)

  pure def initVal(x: int): int =
    NODES.fold(0, (acc, nd) => {
      val isInit = nd < N0
      val h = ht(nd)
      if (x == TOK(nd)) (if (nd == HEAD) 0 else if (isInit) nd + 1 else 0)
      else if (x == KEY(nd)) (if (nd == HEAD) -INF else if (isInit) pfx(INIT[nd]) else 0)
      else if (x == VB(nd)) (if (isInit) enc(nd, false) else enc(NIL, false))
      else if (x == VT(nd)) (if (isInit) nd + 1 else 0)
      else if (x == CNT(nd)) (if (isInit) 1 else 0)     // no inserter share
      else LEVELS.fold(acc, (a, l) =>
        if (x == LS(nd, l))
          enc(if ((nd == HEAD or isInit) and l < h) nextInit(if (nd == HEAD) -1 else nd, l) else NIL, false)
        else if (x == LG(nd, l)) (if (nd == HEAD) 0 else if (isInit) nd + 1 else 0)
        else a)
    }) + (if (x >= BLK(0) and x < BLK(BLOCKS)) (if (x - BLK(0) < N0) 50 + x - BLK(0) else 90 + x - BLK(0)) else 0)
       + (if (x >= BKEY(0) and x < BKEY(BLOCKS) and x - BKEY(0) < N0) INIT[x - BKEY(0)] else 0)

  // the first free node of height h, and the free node after x of its height
  pure def nextFree0(h: int): int = minOf(POOL.filter(q => q >= N0 and HEIGHTS[q] == h), NIL)
  pure def nextFree(x: int): int = minOf(POOL.filter(q => q > x and HEIGHTS[q] == HEIGHTS[x]), NIL)

  // free nodes are on their height's stack in index order
  pure def initMem(x: int): int = {
    val hd = HTS.filter(h => x == FHD(h))
    val nx = POOL.filter(q => q >= N0 and x == FNX(q))
    val cn = POOL.filter(q => q >= N0 and x == FCN(q))
    if (hd != Set()) enc(nextFree0(minOf(hd, 0)), false)
    else if (HTS.exists(h => x == FHC(h))) 0
    else if (nx != Set()) enc(nextFree(minOf(nx, 0)), false)
    else if (cn != Set()) 0
    else initVal(x)
  }

  action init = {
    s' = {
      mem: LOCS.mapBy(x => [{ ts: 0, v: initMem(x) }]),
      clock: 1,
      free: POOL.mapBy(x => x >= N0),
      bfree: BLKS.mapBy(b => b >= N0),
      tok: N0 + 1,
      spec: KEYS.mapBy(k => {
        val at = 0.to(N0 - 1).filter(q => INIT[q] == k)
        if (at == Set()) 0 else 50 + minOf(at, 0) }),
      procs: PIDS.mapBy(p => { ...IDLE0, coh: LOCS.mapBy(x => 0) }),
      faults: Set(),
    }
  }

  val quiescent = PIDS.forall(p => stopped(s.procs.get(p).pc))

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
    {
      // a crash: the process dies inside a call and never takes another step
      nondet p = oneOf(PIDS)
      val m = s.procs.get(p)
      all {
        CRASHABLE.contains(p),
        not(stopped(m.pc)),
        m.pc != "idle",
        s' = s.upd(p, { ...m, pc: "crashed" }),
      }
    },
    all { quiescent, s' = s },
  }

  // ---- properties, on the latest contents of memory -------------------

  def nxt(x: int, l: int): int = succOf(now(s, LS(x, l)))
  def live(x: int): bool = not(markOf(now(s, LS(x, 0)))) and not(markOf(now(s, VB(x))))
  def blockOf(x: int): int = succOf(now(s, VB(x)))
  def keyOf(x: int): int = now(s, BKEY(blockOf(x)))

  def walkAt(l: int): { out: List[int], at: int } =
    range(0, POOLN + 1).foldl({ out: List(), at: nxt(HEAD, l) }, (acc, i) =>
      if (acc.at == NIL or not(okNode(acc.at))) acc
      else { out: acc.out.append(acc.at), at: nxt(acc.at, l) })

  def walk(l: int): List[int] = walkAt(l).out
  def onLevel(l: int, x: int): bool = walk(l).indices().exists(i => walk(l)[i] == x)

  val noFault = s.faults == Set()

  val noCycle = LEVELS.forall(l => walkAt(l).at == NIL)

  val noDangling = LEVELS.forall(l => walk(l).foldl(true, (a, x) =>
    a and x != HEAD and not(s.free.get(x)) and HEIGHTS[x] > l))

  val sorted = LEVELS.forall(l => {
    val w = walk(l)
    w.indices().filter(i => i > 0).forall(i => {
      val ka = keyOf(w[i - 1])
      val kb = keyOf(w[i])
      ka < kb or (ka == kb and (not(live(w[i - 1])) or not(live(w[i])))) })
  })

  val matchesSpec = KEYS.forall(k => {
    val vals = walk(0).foldl(Set(), (a, x) =>
      if (live(x) and keyOf(x) == k) a.union(Set(now(s, BLK(blockOf(x))))) else a)
    vals == (if (s.spec.get(k) == 0) Set() else Set(s.spec.get(k))) })

  val towersOk = LEVELS.forall(l => l == 0 or
    walk(l).foldl(true, (a, x) => a and (not(live(x)) or onLevel(0, x))))

  // What a crashed process may leave behind: the node it was inserting or
  // removing (n), its new pair (mb), and that node's pair.  Without crashes
  // this is exact.
  def crashedProcs: Set[int] = PIDS.filter(p => s.procs.get(p).pc == "crashed")
  def heldNodes: Set[int] =
    crashedProcs.map(p => s.procs.get(p).n).union(crashedProcs.map(p => s.procs.get(p).hold))
      .filter(x => x != NIL)
  def heldBlocks: Set[int] =
    crashedProcs.map(p => s.procs.get(p).mb).filter(b => b != NIL)
      .union(heldNodes.map(x => blockOf(x)).filter(b => b >= 0))
  def linked0: Set[int] = walk(0).foldl(Set(), (a, x) => a.union(Set(x)))

  val noLeak = quiescent implies and {
    POOL.filter(x => not(s.free.get(x))).exclude(linked0).subseteq(heldNodes),
    linked0.forall(x => not(s.free.get(x))),
    LEVELS.forall(l => walk(l).foldl(true, (a, x) => a and (live(x) or heldNodes.contains(x)))),
    BLKS.filter(b => not(s.bfree.get(b))).exclude(linked0.map(x => blockOf(x))).subseteq(heldBlocks),
    linked0.forall(x => not(s.bfree.get(blockOf(x)))),
  }

  // each pool's stack holds exactly the free nodes of its height, once each
  val poolOk = POOLS != "stack" or HTS.forall(h => {
    val w = poolWalk(s, h)
    w.ok and w.out.foldl(Set(), (a, x) => a.union(Set(x))) ==
             POOL.filter(x => s.free.get(x) and HEIGHTS[x] == h)
  })

  val safety = and { noFault, noCycle, noDangling, sorted, matchesSpec, towersOk, noLeak, poolOk }

  // Lock-freedom.  The scripts are finite, so a lock-free protocol ends every
  // execution with every process finished or dead, whatever the scheduling:
  // fairness is asked only of the system as a whole, never of a process, so
  // a process that waits for another (one that is paused or has died) fails
  // it.  A violation is a cycle of steps, or a state where every step left
  // changes nothing.
  temporal progress = weakFair(step, s) implies eventually(quiescent)

  // witnesses, expected to be violated
  val neverQuiet = not(quiescent)
  // a crash leaves something behind at quiescence
  val neverCrashLeak = not(quiescent and crashedProcs != Set() and
    (POOL.exists(x => not(s.free.get(x)) and not(linked0.contains(x))) or
     BLKS.exists(b => not(s.bfree.get(b)) and not(linked0.map(x => blockOf(x)).contains(b)))))
  // a process dies part way through a node's reuse
  val neverPartialReuse = PIDS.forall(p => {
    val m = s.procs.get(p)
    not(m.pc == "crashed" and m.pend != []) })
  // an eviction is under way past its kill
  val neverEvict = PIDS.forall(p => s.procs.get(p).pc != "VR")
  // a scan restarts after returning a key (R1)
  val neverScanRestart = PIDS.forall(p => {
    val m = s.procs.get(p)
    not(m.md == "scan" and m.pc == "F0" and m.rset != Set()) })
  // some load had more than one write to choose from
  val neverStale = PIDS.forall(p => choices(s, p) <= 1)
}


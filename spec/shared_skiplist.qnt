// -*- mode: Bluespec; -*-
//
// Quint model of a PROPOSED lock-free skiplist for libshr.
//
// This is a design model, written before any C.  It checks the protocol a
// shared memory skiplist would follow, using the techniques of shared_q
// and shared_map: double word CAS, values from ID_CNTR that are never
// reused, memory that is never unmapped, and readers that copy and then
// validate.
//
// Structure
//
//   node      a tower of height h with one link per level, a key, a value,
//             its token, and a count of the parties that may still link or
//             unlink it.  Nodes are TYPE-STABLE: a freed node goes back to
//             a pool for its height and is only ever reused as a node of
//             that height (as queue nodes are, through FREE_HEAD), never
//             handed to the data allocator.  So a word read from a freed
//             node is always a token, a link or a key of SOME incarnation.
//   link      one double word: low = successor slot and mark bit, high = a
//             generation stamp taken from ID_CNTR by every write of the
//             link, including the writes that reset it when the node is
//             reused.  So a link never holds the same double word twice.
//   head      a tower of height MAXH that is never freed.
//
// The rules of the protocol
//
//   S1  Every write of a link takes a new stamp, and every CAS and every
//       validation of a link compares the whole double word.  A link that
//       reads the same twice has not been written in between: its owner has
//       not been reused and its successor has not changed, even to another
//       incarnation of the same slot.  (CHECK_GEN)
//
//       The first version of this model put the OWNER's token in the high
//       word instead.  The checker found the ABA that allows: a get holds
//       (head -> node 0) with node 0 marked; node 0 is unlinked, freed,
//       reused for another key and inserted after the head again; the head
//       link is again (0, unmarked, owner 0), and the get's stale unlink
//       CAS removes the new key.  Configuration sl_recycle_get.
//
//   S2  A marked link is frozen: no CAS expects a marked value, so a marked
//       node's successor at that level cannot change.  A node is unlinked
//       by marking its levels top down.  With V1 (below) the removal itself
//       is the dead flag in the value word, set first; without it, marking
//       level 0 is the removal, a CAS from the level 0 link the remover's
//       search validated.
//
//   S3  Traversal reads pred's link, then curr's token and key, then
//       curr's link, then re-reads pred's link (VALIDATE_LINK) and then
//       pred's token (VALIDATE_TOK).  Any difference restarts the search
//       from the head.  The token re-read is needed after a descent: a
//       search that stops at pred on level l+1 then reads pred's link on
//       level l, and if pred has been freed and reused in between, both
//       reads of that link come from the new incarnation and agree.  The
//       token shows the change.  (Found by TLC in sl_adjacent_large, where
//       random simulation had passed; sl_reuse_pred is the small case.)
//       This holds when the link read is NIL too: an end of level is
//       validated like any other step.  With S1, S6 and the token, an
//       unchanged pred link means curr stayed linked, so was not freed, so
//       everything read from curr belongs to one incarnation; curr's own
//       token is checked when curr becomes pred.
//
//   S4  A search unlinks every marked node it meets (helping), with a CAS
//       on pred's link from the word it validated to (curr's successor,
//       unmarked).  A search that descends to a level where pred's own link
//       is marked restarts from the head; marking is top down, so it then
//       meets that node marked one level up and unlinks it.  Without this a
//       search can end on a frozen pred, every CAS from it fails, and an
//       inserter retries for ever.  (A liveness rule: the model's state
//       space was unbounded without it, since each retry takes new stamps.)
//
//   S5  An inserter links level 0 first (the insert), then each upper
//       level: CAS its own link to the successor found (it stops if the
//       link is marked), then CAS pred's link.  When it has finished, if its
//       node has been marked meanwhile it searches again, so any level it
//       linked after the remover's cleanup is unlinked.  (LATE_CLEANUP)
//       Under weak memory this needs a full fence on each side, between
//       the inserter's last link CAS and its mark check, and between the
//       remover's level 0 mark and its cleanup search: see
//       shared_skiplist_wm.qnt.
//
//   S6  A node starts with a count of 2: one for its inserter, one for its
//       remover.  Each gives up its share after its final search; the one
//       that takes the count to 0 frees the node.  (COUNT_FREE; when off,
//       the remover frees at once and the inserter does nothing.)
//
//   S7  The final search of a remover, and the late cleanup of S5, look for
//       the NODE, not the key: at each level they go on past other nodes
//       with the same key until they reach it or a greater key.  A dead
//       node and a live node of the same key can both be linked, and an
//       inserter can link its new node in front of the dead one; a search
//       that stopped at the first node with the key would leave the dead
//       node linked behind it, to be freed.  Configuration sl_readd.
//       (SEEK_NODE)
//
//   A remover that loses a race may mark an upper level of a node that has
//   since been reused.  That costs the new node that index level (the next
//   search unlinks it there) but never its membership: level 0 is marked
//   only by a CAS from the validated word.
//
// Values and put (rules V1 to V4).  A node's key and value live in a
// separate PAIR, allocated and freed as the map's pairs are, named by the
// node's VALUE WORD: a double word (pair, token) plus a dead flag.  Tokens
// come from ID_CNTR, and reusing a node resets its value word with a new
// token.  A put of a present key makes a new pair with the same key, so
// every pair a node incarnation names holds the same key.
//
// Keys (rules K1, K2).  The node holds a short key PREFIX, fixed for an
// incarnation (the model's prefix is key / PDIV).  A search compares
// prefixes, which S3 validates as it did the whole key; only when the
// prefixes are equal does it read the pair, as the map compares its hash
// tag before reading a pair.
//
//   K1  Reading the key from the pair: read the value word, read the key
//       from the pair it names, re-read the value word.  If the word has
//       changed (a put replaced the pair and may have freed it), read
//       again; every pair of the incarnation holds the same key, so the
//       search need not restart.  Any comparison result, including "not
//       this key", is acted on only after the re-read.  (VALIDATE_KEY)
//   K2  A node's pair is freed when the node is freed (its count reaches
//       0), not when it dies: a dead node stays linked, and searches still
//       read its key to pass it.  A put frees the pair it replaces at once.
//       (PAIR_AT_FREE)
//
//   V1  The value word decides a key's value and its death.  put replaces
//       (pair, token) with one DWCAS and frees the old pair at once;
//       remove sets the dead flag with one DWCAS, and that is the removal
//       (the pair is freed later, K2).
//       The links are marked only after the node is dead.  (DEATH_IN_VALUE;
//       when off, the level 0 mark is the removal as before and a put can
//       land on a node already removed)
//   V2  After reading a node's value word, re-read the node's token: if the
//       node has been reused since the search found it, the word belongs to
//       another key.  Restart the search.  (CHECK_INC)
//   V3  get copies the value block, then re-reads the value word; a change
//       restarts it.  The block may have been freed and reused.  (map rule
//       R4; VALIDATE_VALUE)
//   V4  An operation that finds a dead node marks its levels top down
//       itself (read the link, check the token as in V2, DWCAS the mark
//       from the word read), then searches again.  The remover that killed
//       the node does the same marking, then its cleanup (S6, S7).
//
// An add or put of a key whose node is dead must not insert beside it: it
// helps (V4), its next search unlinks the dead node, and it inserts then.
// A put that finds no node inserts one, as add does; if its insert loses to
// another insert of the key, it replaces that node's value instead.
//
// Eviction (rules E1 to E3), for a skiplist with a size limit.  EVICT names
// the end that is given up when an add or put cannot allocate: "low" (the
// smallest key, for a max-queue) or "high" (the largest, for a min-queue).
// "none" makes running out of nodes or pairs a fault of the configuration.
//
//   E1  The victim is the live node at that end: the first node at level 0
//       for "low", found by a search for a key below every key; the last,
//       the level 0 pred of a search for a key above every key, for "high".
//       It is removed as remove does: read its value word, check its token
//       (V2), set the dead flag by DWCAS (V1), mark its levels, clean up.
//       A dead victim is helped (V4) and the search made again.
//   E2  The evicting thread takes the node and pair it freed itself, before
//       any other thread can (the map gives an evicted block straight to
//       the evicting thread), and takes the node whatever its height: a
//       tower's height only balances the list.  If its release did not free
//       the node (the victim's inserter still holds a share), or what it
//       freed is not enough, the call returns SH_ERR_NOMEM.
//   E3  Admission (ADMIT): a key worse than the victim, one that would
//       itself be evicted first, is refused rather than evicting a better
//       one.  A full skiplist then keeps the best keys.
//
// An eviction is the remove of the end key, so the same steps are a pop.
// What it guarantees: the victim was at the end at SOME moment during the
// call, not necessarily when it is killed, since a key beyond it may be
// inserted in between (witness neverLateEvict).
//
// Range scans (rule R1).  scan(lo, hi) returns the pairs with lo <= key <=
// hi in key order (in a script, key is lo and h is hi).  It is a search for
// lo that goes on along level 0: at each node it reads the value word,
// checks the node's token (V2), skips a dead node, copies the pair and
// re-reads the value word (V3), records the pair, and then continues the
// search at level 0 from that node as pred, seeking a key above the last
// one returned.  Every hop is validated as a search's is (S3).
//
//   R1  A scan that must restart (any S3 or V2 failure) restarts from the
//       head seeking a key ABOVE THE LAST ONE IT RETURNED, never from lo.
//       (SCAN_RESUME; without it a scan returns a key twice)
//
// Guarantee, weak consistency, not a snapshot: keys come back strictly
// increasing and in range; each pair returned was present with that value
// at some moment during the scan; every key in range that was present for
// the whole scan is returned.  A key added or removed meanwhile may or may
// not be.
//
// Granularity: one step per read or CAS of shared memory, with these
// reductions, each sound for safety because a failed attempt has no effect
// or because the writes are to a node no other thread can yet reach:
//
//   - allocating a node (new token, key, value, reset links, count) is one
//     step
//   - a node's prefix is immutable in an incarnation and is covered by S3
//   - reading a key from a pair, or copying a value, is one step; K1 and V3
//     cover them
//   - a read-then-CAS loop on a node's own link (mark one upper level; set
//     an upper link's successor unless marked) is one step
//
// Checked with a ghost map `spec`, updated at the linearisation points
// (level 0 insert CAS, value word replace, value word death):
//
//   - the live nodes reachable at level 0 equal `spec`, with their values
//   - every level is sorted, has no cycle, and reaches no free node
//   - every result was true of `spec` at some moment during the call
//   - at quiescence no node is leaked and no marked node is still linked

// Configurations are in shared_skiplist_configs.qnt, the variants with a
// rule removed in shared_skiplist_variants.qnt, and eviction in
// shared_skiplist_evict.qnt.

module shared_skiplist {

  // one list of operations per process; h is the tower height for add
  const SCRIPTS: List[List[{ op: str, key: int, h: int }]]

  const MAXH: int             // levels
  const HEIGHTS: List[int]    // height of each pool node, fixed for its life
  const INIT: List[int]       // sorted keys present at start; node i holds INIT[i]
  const BLOCKS: int           // pairs; pair i holds node i's initial key and value
  const PDIV: int             // a key's prefix is key / PDIV (1: every key its own prefix)

  // Protocol switches.  All true is the protocol; each false removes one
  // rule, to show the model detects its absence.
  const CHECK_GEN: bool       // S1
  const VALIDATE_LINK: bool   // S3, re-read pred's link
  const VALIDATE_TOK: bool    // S3, re-read pred's token
  const LATE_CLEANUP: bool    // S5, search again if marked while linking
  const COUNT_FREE: bool      // S6
  const SEEK_NODE: bool       // S7
  const DEATH_IN_VALUE: bool  // V1
  const CHECK_INC: bool       // V2
  const VALIDATE_VALUE: bool  // V3
  const VALIDATE_KEY: bool    // K1
  const PAIR_AT_FREE: bool    // K2
  const CRASHABLE: Set[int]   // processes that may die at any point inside a call
  const EVICT: str            // "none", "low" or "high" (E1)
  const ADMIT: bool           // E3
  const SCAN_RESUME: bool     // R1
  // Node pools.  "ghost": a free node is a flag and allocation one step.
  // "stack": one lock-free stack per tower height, as the data allocator
  // keeps a size class (free_data_slots, lookup_freed_data): the head is
  // (top, counter) in one double word, a free node holds its next and the
  // counter it was pushed at in two allocator words, and a pop is three
  // steps (read the head, read top's next, DWCAS the head).
  const POOLS: str
  const POOL_GEN: bool        // the pop's DWCAS compares the counter too
  const ALIAS: str            // "none"; "link" or "vword": the allocator words
                              // are level 0's link or the value word

  type Link = { s: int, m: bool, g: int }
  type VWord = { b: int, t: int, d: bool }     // value block, token, dead
  type Node = { tok: int, key: int, vw: VWord, nx: List[Link], cnt: int, free: bool,
                fnx: int, fcn: int }   // allocator words: next free node, counter
  type Block = { key: int, v: int, free: bool }

  type Proc = {
    pc: str,
    opi: int,
    key: int,
    n: int,             // node being inserted or removed
    ntok: int,          // its token
    // search
    sret: str,          // where the search returns to
    l: int,             // level
    pred: int,
    ptok: int,          // pred's token (for the witnesses only)
    w: Link,            // pred's link as read
    curr: int,
    ct: int,            // curr's token, key, link as read
    ck: int,
    cw: Link,
    preds: List[int],   // per level: pred, its link as validated, succ
    pws: List[Link],
    succs: List[int],
    fn: int,            // level 0 result: node, token, key, link
    ftok: int,
    fk: int,
    fcw: Link,
    mb: int,            // value block of this add or put
    rvw: VWord,         // value word as read (V2, V3)
    kw: VWord,          // curr's value word as read for its key (K1)
    sk: int,            // the key a search seeks: the call's key, or an end (E1)
    ev: bool,           // this call has evicted, or is evicting
    dret: str,          // where marking a removed node goes after its cleanup
    fpn: int,           // level 0 pred of the last search, and its token (E1 "high")
    fpt: int,
    ends: Set[int],     // the end keys of spec seen while evicting (ghost)
    scan: bool,         // this call is a scan of [key, shi]
    shi: int,
    last: int,          // the last key it returned
    rset: Set[int],     // the keys it returned
    always: Set[int],   // keys in range present at every moment since it began (ghost)
    sseen: int -> Set[int],  // values of each key in range seen since it began (ghost)
    hl: int,            // helping (V4): level, link as read, where to go after
    hx: Link,
    hret: str,
    ul: int,            // level being linked or marked
    tgt: int,           // node a cleanup search looks for (S7), or NIL
    rv: int,
    seen: Set[int],
    nh: int,            // popping a node (POOLS = "stack"): its height, the head
    nlo: int,           // as read (top, counter), top's next, and where to go
    nhi: int,           // after ("alloc" or "put")
    nnx: int,
    nret: str,
    hold: int,          // a node an eviction freed and kept for this call (E2)
  }

  type State = {
    nodes: int -> Node,
    blocks: int -> Block,
    tok: int,           // ID_CNTR: tokens and stamps
    spec: int -> int,
    procs: int -> Proc,
    faults: Set[str],
    late: bool,         // an eviction killed a key no longer at the end (witness)
    refused: bool,      // a full skiplist refused a key (E3; witness)
    nomem: bool,        // an add or put evicted and still found no room (E2; witness)
    fhd: int -> int,    // per tower height: the pool's head, top and counter
    fhc: int -> int,
  }

  pure val NIL = -1
  pure val INF = 1000
  pure val POOLN = length(HEIGHTS)
  pure val HEAD = POOLN
  pure val PIDS = 0.to(length(SCRIPTS) - 1)
  pure val POOL = 0.to(POOLN - 1)
  pure val LEVELS = 0.to(MAXH - 1)
  pure val N0 = length(INIT)
  pure val KEYS =
    PIDS.fold(INIT.foldl(Set(), (a, k) => a.union(Set(k))),
              (a, p) => SCRIPTS[p].foldl(a, (x, o) => x.union(Set(o.key))))

  pure def ht(x: int): int = if (x == HEAD) MAXH else HEIGHTS[x]

  pure def minOf(xs: Set[int], dflt: int): int =
    if (xs == Set()) dflt else xs.fold(INF, (a, x) => if (x < a) x else a)

  pure def rep(n: int, x: a): List[a] = range(0, n).foldl(List(), (acc, i) => acc.append(x))

  pure def sameLink(a: Link, b: Link): bool =
    a.s == b.s and a.m == b.m and (not(CHECK_GEN) or a.g == b.g)

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond) { ...s, faults: s.faults.union(Set(msg)) } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  pure def link(s: State, x: int, l: int): Link = s.nodes.get(x).nx[l]

  // write link l of x with a new stamp
  pure def setLink(s: State, x: int, l: int, succ: int, mk: bool): State =
    { ...s, tok: s.tok + 1,
      nodes: s.nodes.setBy(x, nd => { ...nd, nx: nd.nx.replaceAt(l, { s: succ, m: mk, g: s.tok }) }) }

  // DWCAS on link l of x from the word expected to (nsucc, unmarked).  The
  // expected word is always built unmarked (S2): a search may validate a
  // pred whose link is already marked, and its CAS must then fail.
  pure def casLink(s: State, x: int, l: int, want: Link, nsucc: int): (bool, State) =
    if (sameLink(link(s, x, l), { ...want, m: false })) (true, setLink(s, x, l, nsucc, false))
    else (false, s)

  pure def freeNode(s: State, x: int): State =
    (if (POOLS == "stack") pushNode(s, x)
     else { ...s, nodes: s.nodes.setBy(x, nd => { ...nd, free: true }) })
      .flt(s.nodes.get(x).free, "double free")

  // ---- node pools (POOLS = "stack") ----
  pure val HTS = 1.to(MAXH)
  pure def okPool(x: int): bool = x == NIL or POOL.contains(x)

  // where a free node keeps its next: its allocator word, or with ALIAS a
  // word the skiplist also uses
  pure def nextOf(nd: Node): int =
    if (ALIAS == "link") nd.nx[0].s else if (ALIAS == "vword") nd.vw.b else nd.fnx

  // push node x on the stack of its height.  One step: a push writes only
  // the free node's allocator words before its DWCAS, and a push that loses
  // the DWCAS writes them again.
  pure def pushNode(s: State, x: int): State = {
    val h = HEIGHTS[x]
    val top = s.fhd.get(h)
    val c = s.fhc.get(h)
    { ...s, fhd: s.fhd.set(h, x), fhc: s.fhc.set(h, c + 1),
      nodes: s.nodes.setBy(x, nd => {
        val nd1 = { ...nd, fnx: top, fcn: c, free: true }
        if (ALIAS == "link") { ...nd1, nx: nd.nx.replaceAt(0, { s: top, m: false, g: c }) }
        else if (ALIAS == "vword") { ...nd1, vw: { b: top, t: c, d: false } }
        else nd1 }) }
  }

  // the free nodes of height h, from the head; ok is false on a cycle or a
  // next that is not a pool node
  pure def poolWalk(s: State, h: int): { out: List[int], at: int, ok: bool } =
    range(0, POOLN + 1).foldl({ out: List(), at: s.fhd.get(h), ok: true }, (a, i) =>
      if (a.at == NIL or not(a.ok)) a
      else if (not(POOL.contains(a.at)) or a.out.indices().exists(j => a.out[j] == a.at))
        { ...a, ok: false }
      else { out: a.out.append(a.at), at: nextOf(s.nodes.get(a.at)), ok: true })

  // give up one share of node x (S6); the last one frees it
  pure def release(s: State, x: int): State = {
    val c = s.nodes.get(x).cnt - 1
    val s1 = { ...s, nodes: s.nodes.setBy(x, nd => { ...nd, cnt: c }) }
    if (c == 0) retire(s1, x) else s1
  }

  pure def valueOf(p: int, opi: int): int = 100 + 10 * p + opi

  pure val VW0: VWord = { b: NIL, t: 0, d: false }

  pure def pfx(k: int): int = k / PDIV

  // free a published node, and with K2 its pair
  pure def retire(s: State, x: int): State = {
    val b = s.nodes.get(x).vw.b
    if (PAIR_AT_FREE and b != NIL) freeBlock(freeNode(s, x), b) else freeNode(s, x)
  }

  pure def freeBlock(s: State, b: int): State =
    { ...s, blocks: s.blocks.setBy(b, x => { ...x, free: true }) }
      .flt(s.blocks.get(b).free, "double free of a block")

  pure def setVW(s: State, x: int, w: VWord): State =
    { ...s, nodes: s.nodes.setBy(x, nd => { ...nd, vw: w }) }

  // V2: has the node found by the search been reused?
  pure def reused(s: State, me: Proc): bool =
    CHECK_INC and s.nodes.get(me.fn).tok != me.ftok

  // V4: help mark node fn, then search again and go to ret
  pure def help(me: Proc, ret: str): Proc =
    { ...me, pc: "H1", hl: ht(me.fn) - 1, hret: ret }

  pure val L0: Link = { s: NIL, m: false, g: 0 }
  pure val IDLE: Proc = {
    nh: 0, nlo: NIL, nhi: 0, nnx: NIL, nret: "", hold: NIL,
    pc: "idle", opi: 0, key: -1, n: NIL, ntok: 0, sret: "", l: 0,
    pred: HEAD, ptok: 0, w: L0, curr: NIL, ct: 0, ck: 0, cw: L0,
    preds: rep(MAXH, HEAD), pws: rep(MAXH, L0), succs: rep(MAXH, NIL),
    fn: NIL, ftok: 0, fk: INF, fcw: L0, mb: NIL, rvw: { b: NIL, t: 0, d: false }, kw: { b: NIL, t: 0, d: false },
    hl: 0, hx: L0, hret: "", ul: 0, tgt: NIL, rv: 0, seen: Set(),
    sk: 0, ev: false, dret: "D4", fpn: HEAD, fpt: 0, ends: Set(),
    scan: false, shi: 0, last: -INF, rset: Set(), always: Set(), sseen: Map(),
  }

  pure def finish(s0: State, p: int, me: Proc, res: str): State = {
    val seen = me.seen.union(Set(s0.spec.get(me.key)))
    // a node an eviction kept (E2) and the call did not use goes back
    val s = if (me.hold != NIL) freeNode(s0, me.hold) else s0
    s.flt(res == "absent" and not(seen.contains(0)), "reported absent, never absent")
     .flt(res == "exists" and seen.forall(x => x == 0), "reported exists, never present")
     .flt(res == "value" and not(seen.contains(me.rv)), "returned a value the key never had")
     .flt(res == "scan" and not(me.always.subseteq(me.rset)),
          "a scan missed a key present throughout")
     .flt(res == "full" and not(me.ends.exists(e => e != NIL and worse(me.key, e))),
          "refused a key that was never worse than the end")
     .upd(p, { ...IDLE, opi: me.opi + 1 })
  }

  // the working registers of a search, dead outside it
  pure def clearSearch(me: Proc): Proc =
    { ...me, pred: HEAD, ptok: 0, w: L0, curr: NIL, ct: 0, ck: 0, cw: L0, kw: VW0 }

  pure def search(me: Proc, ret: str): Proc = { ...me, pc: "F0", sret: ret, tgt: NIL }

  // ---- eviction (E1 to E3) ----
  pure val LOWKEY = -INF + 1
  pure val HIGHKEY = INF - 1

  // the key at the evicted end of spec, NIL if spec is empty
  pure def endNow(s: State): int = {
    val ks = KEYS.filter(k => s.spec.get(k) != 0)
    if (ks == Set()) NIL
    else if (EVICT == "high") ks.fold(-INF, (a, k) => if (k > a) k else a)
    else minOf(ks, NIL)
  }
  // would key k be evicted before key v?
  pure def worse(k: int, v: int): bool = if (EVICT == "high") k > v else k < v

  pure def startEvict(s: State, me: Proc): Proc =
    search({ ...me, ev: true, sk: if (EVICT == "high") HIGHKEY else LOWKEY,
                    ends: Set(endNow(s)) }, "V1")

  // end the call without storing: give back the unpublished node and pair
  pure def giveUp(s: State, p: int, me: Proc, res: str): State = {
    val s1 = if (me.n != NIL) freeNode(s, me.n) else s
    val s2 = if (me.mb != NIL) freeBlock(s1, me.mb) else s1
    finish({ ...s2, nomem: s2.nomem or res == "nomem" }, p, { ...me, n: NIL, mb: NIL }, res)
  }

  // allocate what an add or put still needs, then go on; on failure evict
  // once (E2), else SH_ERR_NOMEM
  pure def alloc(s: State, p: int, me: Proc): State = {
    val o = SCRIPTS[p][me.opi]
    val bk = if (me.mb != NIL) me.mb
             else minOf(0.to(BLOCKS - 1).filter(b => s.blocks.get(b).free), NIL)
    val sb = if (me.mb != NIL or bk == NIL) s
             else { ...s, blocks: s.blocks.set(bk, { key: o.key, v: valueOf(p, me.opi), free: false }) }
    val me1 = { ...me, mb: bk }
    val noEvict = (EVICT == "none")
    if (bk == NIL)
      if (noEvict) s.flt(true, "out of blocks").upd(p, { ...me, pc: "end" })
      else if (me.ev) giveUp(s, p, me, "nomem")
      else s.upd(p, startEvict(s, me))
    else if (o.op == "put")
      sb.upd(p, search(me1, "P1"))
    else
      needNode(sb, p, me1, o.h, "alloc")
  }

  // a node of height h for the add or put of me: the node an eviction kept
  // (E2), else one from the pool; then search ("alloc") or link it ("put")
  pure def needNode(s: State, p: int, me: Proc, h: int, ret: str): State =
    if (me.hold != NIL) gotNode(s, p, { ...me, hold: NIL }, me.hold, ret)
    else if (POOLS == "stack") s.upd(p, { ...me, pc: "N1", nh: h, nret: ret })
    else {
      val x = pickNode(s, h)
      if (x != NIL) gotNode(s, p, me, x, ret) else noNode(s, p, me)
    }

  pure def gotNode(s: State, p: int, me: Proc, x: int, ret: str): State = {
    val me1 = { ...me, n: x, ntok: s.tok }
    val s1 = initNode(s, x, me.key, me.mb)
    if (ret == "alloc") s1.upd(p, search(me1, "A1")) else s1.upd(p, { ...me1, pc: "A1" })
  }

  // no free node: evict once (E2), else SH_ERR_NOMEM
  pure def noNode(s: State, p: int, me: Proc): State =
    if (EVICT == "none") s.flt(true, "out of nodes").upd(p, { ...me, pc: "end" })
    else if (me.ev) giveUp(s, p, me, "nomem")
    else s.upd(p, startEvict(s, me))

  // the final search of S5 / S6, which must reach node n itself (S7)
  pure def cleanup(me: Proc, ret: str): Proc =
    { ...me, pc: "F0", sret: ret, tgt: if (SEEK_NODE) me.n else NIL }

  // a free node of height h (POOLS = "ghost")
  pure def pickNode(s: State, h: int): int = {
    val want = minOf(POOL.filter(q => s.nodes.get(q).free and HEIGHTS[q] == h), NIL)
    // E2: with eviction, any height will do
    if (want != NIL or EVICT == "none") want
    else minOf(POOL.filter(q => s.nodes.get(q).free), NIL)
  }

  // reuse node x for key k with value block b: a new token, its links and
  // value word reset with new stamps; the allocator words are left alone
  pure def initNode(s: State, x: int, k: int, b: int): State =
    { ...s, tok: s.tok + 1,
      nodes: s.nodes.setBy(x, nd => { ...nd, tok: s.tok, key: k, vw: { b: b, t: s.tok, d: false },
                                      nx: rep(MAXH, { s: NIL, m: false, g: s.tok }),
                                      cnt: 2, free: false }) }

  pure def advance(s: State, p: int): State = {
    val me = s.procs.get(p)
    val pc = me.pc
    val script = SCRIPTS[p]

    if (pc == "idle")
      if (me.opi >= length(script))
        s.upd(p, { ...me, pc: "end" })
      else {
        val o = script[me.opi]
        val base = { ...me, key: o.key, sk: o.key, seen: Set(s.spec.get(o.key)) }
        // add and put fill a private pair first
        if (o.op == "add" or o.op == "put")
          alloc(s, p, base)
        else if (o.op == "scan") {
          val inr = KEYS.filter(k => k >= o.key and k <= o.h)
          s.upd(p, search({ ...base, scan: true, shi: o.h,
                            always: inr.filter(k => s.spec.get(k) != 0),
                            sseen: inr.mapBy(k => Set(s.spec.get(k))) }, "S1"))
        }
        else
          s.upd(p, search(base, if (o.op == "get") "G1" else "D1"))
      }

    // ---- search (S3, S4) ----------------------------------------------
    else if (pc == "F0" and me.scan and not(SCAN_RESUME) and me.sk != me.key)
      s.upd(p, { ...me, sk: me.key })                 // without R1: restart from lo
    else if (pc == "F0")
      // a search starts with clean registers, so a restart returns to a
      // state already seen (dead values would only enlarge the state space)
      s.upd(p, clearSearch({ ...me, pc: "F1", l: MAXH - 1,
                             preds: IDLE.preds, pws: IDLE.pws, succs: IDLE.succs,
                             fn: NIL, ftok: 0, fk: INF, fcw: L0 }))
    else if (pc == "F1") {
      val w = link(s, me.pred, me.l)
      if (w.m)
        s.upd(p, { ...me, pc: "F0" })                 // pred is being removed
      else
        s.upd(p, { ...me, pc: "F2", w: w, curr: w.s })
    }
    else if (pc == "F2")
      if (me.curr == NIL)
        // end of the level: still validate pred (S3), since a link read
        // from a reused pred can be NIL
        s.upd(p, { ...me, pc: "F5", ct: 0, ck: INF, cw: L0 })
      else
        s.upd(p, { ...me, pc: "F3", ct: s.nodes.get(me.curr).tok })
    else if (pc == "F3") {
      // the prefix, in the node (S3 covers it)
      val cp = pfx(s.nodes.get(me.curr).key)
      if (cp != pfx(me.sk))
        // the prefixes decide: any key with prefix cp orders as cp * PDIV
        s.upd(p, { ...me, pc: "F4", ck: cp * PDIV })
      else
        s.upd(p, { ...me, pc: "FK1" })
    }
    // equal prefixes: the key from the pair (K1)
    else if (pc == "FK1")
      s.upd(p, { ...me, pc: "FK2", kw: s.nodes.get(me.curr).vw })
    else if (pc == "FK2")
      if (me.kw.b == NIL)
        s.flt(true, "read the pair of a node never used").upd(p, { ...me, pc: "end" })
      else
        s.upd(p, { ...me, pc: "FK3", ck: s.blocks.get(me.kw.b).key })
    else if (pc == "FK3")
      if (VALIDATE_KEY and s.nodes.get(me.curr).vw != me.kw)
        s.upd(p, { ...me, pc: "FK1" })                // the pair changed: read again
      else
        s.upd(p, { ...me, pc: "F4" })
    else if (pc == "F4")
      s.upd(p, { ...me, pc: "F5", cw: link(s, me.curr, me.l) })
    else if (pc == "F5")
      if (VALIDATE_LINK and not(sameLink(link(s, me.pred, me.l), me.w)))
        s.upd(p, { ...me, pc: "F0" })
      else
        s.upd(p, { ...me, pc: "F6" })
    else if (pc == "F6")
      if (VALIDATE_TOK and s.nodes.get(me.pred).tok != me.ptok)
        s.upd(p, { ...me, pc: "F0" })
      else if (me.cw.m)
        s.upd(p, { ...me, pc: "FU" })
      else if (me.ck < me.sk or (me.tgt != NIL and me.ck == me.sk and me.curr != me.tgt))
        s.upd(p, { ...me, pc: "F2", pred: me.curr, ptok: me.ct, w: me.cw, curr: me.cw.s })
      else
        s.upd(p, { ...me, pc: "FD" })
    else if (pc == "FU") {
      // curr is marked at this level: unlink it from pred
      val r = casLink(s, me.pred, me.l, me.w, me.cw.s)
      if (r._1)
        r._2.upd(p, { ...me, pc: "F2", w: link(r._2, me.pred, me.l), curr: me.cw.s })
      else
        s.upd(p, { ...me, pc: "F0" })
    }
    else if (pc == "FD") {
      val m2 = { ...me, preds: me.preds.replaceAt(me.l, me.pred),
                        pws: me.pws.replaceAt(me.l, me.w),
                        succs: me.succs.replaceAt(me.l, me.curr) }
      if (me.l == 0)
        s.upd(p, clearSearch({ ...m2, pc: me.sret, l: 0, fpn: me.pred, fpt: me.ptok,
                               fn: me.curr, ftok: me.ct, fk: me.ck, fcw: me.cw }))
      else
        s.upd(p, { ...m2, pc: "F1", l: me.l - 1 })
    }

    // ---- get ----------------------------------------------------------
    else if (pc == "G1")
      if (me.fk == me.key) s.upd(p, { ...me, pc: "K2" })
      else finish(s, p, me, "absent")
    else if (pc == "G4")
      s.upd(p, { ...me, pc: "G5", rv: s.blocks.get(me.rvw.b).v })     // copy (V3)
    else if (pc == "G5")
      if (VALIDATE_VALUE and s.nodes.get(me.fn).vw != me.rvw)
        s.upd(p, search(me, "G1"))
      else finish(s, p, me, "value")

    // ---- a node with the key was found: its value word (V1, V2) --------
    else if (pc == "K2")
      s.upd(p, { ...me, pc: "K3", rvw: s.nodes.get(me.fn).vw })
    else if (pc == "K3") {
      val op = SCRIPTS[p][me.opi].op
      val again = if (op == "get") "G1" else if (op == "put") "P1"
                  else if (op == "remove") "D1" else "A1"
      if (reused(s, me))
        s.upd(p, search(me, again))
      else if (me.rvw.d)
        if (op == "get" or op == "remove") finish(s, p, me, "absent")
        else s.upd(p, help(me, again))                // add, put: V4
      else if (op == "get")
        s.upd(p, { ...me, pc: "G4" })
      else if (op == "add")
        finish(freeBlock(freeNode(s, me.n), me.mb), p, me, "exists")
      else if (op == "put")
        s.upd(p, { ...me, pc: "P4" })
      else
        s.upd(p, { ...me, pc: "KD" })
    }

    // ---- put ----------------------------------------------------------
    else if (pc == "P1")
      if (me.fk == me.key)
        s.upd(p, { ...me, pc: "K2" })
      else {
        // no node with the key: insert one, as add does
        needNode(s, p, me, SCRIPTS[p][me.opi].h, "put")
      }
    else if (pc == "P4") {
      // replace the value: one DWCAS on the value word, then free the old block
      if (s.nodes.get(me.fn).vw == me.rvw)
        { ...freeBlock(setVW(s, me.fn, { b: me.mb, t: s.tok, d: false }), me.rvw.b),
          tok: s.tok + 1, spec: s.spec.set(me.key, s.blocks.get(me.mb).v) }
          .finish(p, me, "ok")
      else
        s.upd(p, search(me, "P1"))
    }

    // ---- helping (V4): mark the levels of a dead node ------------------
    else if (pc == "H1")
      if (me.hl < 0) s.upd(p, search(me, me.hret))
      else s.upd(p, { ...me, pc: "H2", hx: link(s, me.fn, me.hl) })
    else if (pc == "H2")
      if (reused(s, me)) s.upd(p, search(me, me.hret))
      else if (me.hx.m) s.upd(p, { ...me, pc: "H1", hl: me.hl - 1 })
      else s.upd(p, { ...me, pc: "H3" })
    else if (pc == "H3")
      if (sameLink(link(s, me.fn, me.hl), me.hx))
        setLink(s, me.fn, me.hl, me.hx.s, true).upd(p, { ...me, pc: "H1", hl: me.hl - 1 })
      else
        s.upd(p, { ...me, pc: "H1" })                 // changed: read it again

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
        val nx = range(0, MAXH).foldl(List(), (a, i) =>
          a.append({ s: if (i < ht(me.n)) me.succs[i] else NIL, m: false, g: s.tok }))
        { ...s, tok: s.tok + 1, nodes: s.nodes.setBy(me.n, nd => { ...nd, nx: nx }) }
          .upd(p, { ...me, pc: "A2" })
      }
    else if (pc == "A2") {
      val r = casLink(s, me.preds[0], 0, me.pws[0], me.n)
      if (r._1)
        { ...r._2, spec: r._2.spec.set(me.key, s.blocks.get(s.nodes.get(me.n).vw.b).v) }
          .upd(p, { ...me, pc: "A3", ul: 1 })
      else
        s.upd(p, search(me, "A1"))
    }
    else if (pc == "A3")
      if (me.ul >= ht(me.n))
        s.upd(p, { ...me, pc: "A6" })
      else if (link(s, me.n, me.ul).m)
        s.upd(p, { ...me, pc: "A6" })                  // being removed: stop
      else
        setLink(s, me.n, me.ul, me.succs[me.ul], false).upd(p, { ...me, pc: "A4" })
    else if (pc == "A4") {
      val r = casLink(s, me.preds[me.ul], me.ul, me.pws[me.ul], me.n)
      if (r._1)
        r._2.upd(p, { ...me, pc: "A3", ul: me.ul + 1 })
      else
        s.upd(p, search(me, "A5"))
    }
    else if (pc == "A5")
      if (me.fn == me.n and me.ftok == me.ntok)
        s.upd(p, { ...me, pc: "A3" })
      else
        s.upd(p, { ...me, pc: "A6" })                  // removed meanwhile
    else if (pc == "A6")
      if (LATE_CLEANUP and link(s, me.n, 0).m)
        s.upd(p, cleanup(me, "A7"))
      else
        s.upd(p, { ...me, pc: "A7" })
    else if (pc == "A7")
      finish(if (COUNT_FREE) release(s, me.n) else s, p, me, "ok")

    // ---- remove (S2) --------------------------------------------------
    else if (pc == "D1")
      if (me.fk != me.key)
        finish(s, p, me, "absent")
      else if (DEATH_IN_VALUE)
        s.upd(p, { ...me, pc: "K2" })
      else
        s.upd(p, { ...me, pc: "D2", n: me.fn, ntok: me.ftok, ul: ht(me.fn) - 1 })
    else if (pc == "KD")
      // V1: the removal is one DWCAS on the value word
      if (s.nodes.get(me.fn).vw == me.rvw)
        { ...(if (PAIR_AT_FREE) setVW(s, me.fn, { ...me.rvw, d: true })
              else freeBlock(setVW(s, me.fn, { ...me.rvw, d: true }), me.rvw.b)),
          spec: s.spec.set(me.key, 0) }
          .upd(p, { ...me, pc: "DM", n: me.fn, ntok: me.ftok, ul: ht(me.fn) - 1 })
      else
        s.upd(p, search(me, "D1"))
    else if (pc == "DM")
      // the node is dead and this remover holds a share, so it is not reused:
      // mark every level, top down, then clean up
      if (me.ul < 0)
        s.upd(p, cleanup(me, me.dret))
      else {
        val x = link(s, me.n, me.ul)
        if (x.m) s.upd(p, { ...me, ul: me.ul - 1 })
        else setLink(s, me.n, me.ul, x.s, true).upd(p, { ...me, ul: me.ul - 1 })
      }

    // ---- scan (R1) ------------------------------------------------------
    else if (pc == "S1")
      // the search stopped at the first node with a key >= sk
      if (me.fn == NIL or me.fk > me.shi)
        finish(s, p, me, "scan")
      else
        s.upd(p, { ...me, pc: "S2" })
    else if (pc == "S2")
      s.upd(p, { ...me, pc: "S3", rvw: s.nodes.get(me.fn).vw })
    else if (pc == "S3")
      if (reused(s, me))
        s.upd(p, search(me, "S1"))                    // R1: sk is still past the last key
      else if (me.rvw.d)
        s.upd(p, { ...me, pc: "S6" })                 // dead: skip it
      else
        s.upd(p, { ...me, pc: "S4", rv: s.blocks.get(me.rvw.b).v })   // copy
    else if (pc == "S4")
      if (VALIDATE_VALUE and s.nodes.get(me.fn).vw != me.rvw)
        s.upd(p, { ...me, pc: "S2" })                 // the pair changed: again
      else {
        val k = me.fk
        val vs = me.sseen.get(k).union(Set(s.spec.get(k)))
        s.flt(k <= me.last or k < me.key or k > me.shi,
              "a scan returned a key twice, out of order or out of range")
         .flt(me.rv == 0 or not(vs.contains(me.rv)),
              "a scan returned a value the key never had")
         .upd(p, { ...me, pc: "S6", last: k, rset: me.rset.union(Set(k)) })
      }
    else if (pc == "S6")
      // go on from this node as pred, seeking a key above the last one seen;
      // a restart (S3, V2) begins again from the head with the same sk (R1),
      // or, without R1, from lo
      s.upd(p, { ...me, pc: "F1", l: 0, pred: me.fn, ptok: me.ftok,
                 sk: me.fk + 1, sret: "S1", tgt: NIL })

    // ---- eviction (E1 to E3) ----------------------------------------------
    else if (pc == "V1") {
      // the victim: the first node, or the level 0 pred of a search past
      // every key
      val v = if (EVICT == "high") me.fpn else me.fn
      val vt = if (EVICT == "high") me.fpt else me.ftok
      if (v == NIL or v == HEAD)
        giveUp(s, p, me, "nomem")                     // nothing to evict
      else
        s.upd(p, { ...me, pc: "V2", fn: v, ftok: vt })
    }
    else if (pc == "V2")
      s.upd(p, { ...me, pc: "V3", rvw: s.nodes.get(me.fn).vw })
    else if (pc == "V3")
      if (reused(s, me))
        s.upd(p, search(me, "V1"))
      else if (me.rvw.d)
        s.upd(p, help(me, "V1"))                      // dead: help, then again
      else {
        // the victim's key, read from its pair under K1 in the C
        val vk = s.nodes.get(me.fn).key
        if (ADMIT and worse(me.key, vk))
          giveUp({ ...s, refused: true }, p, me, "full")   // E3
        else
          s.upd(p, { ...me, pc: "V4" })
      }
    else if (pc == "V4")
      if (s.nodes.get(me.fn).vw == me.rvw) {
        val vk = s.nodes.get(me.fn).key
        val ends = me.ends.union(Set(endNow(s)))
        { ...setVW(s, me.fn, { ...me.rvw, d: true }), spec: s.spec.set(vk, 0),
          late: s.late or vk != endNow(s) }
          .flt(not(ends.contains(vk)), "evicted a key that was never at the end")
          .upd(p, { ...me, pc: "DM", n: me.fn, ntok: me.ftok, ul: ht(me.fn) - 1,
                    sk: vk, dret: "VR", ends: ends })
      } else
        s.upd(p, search(me, "V1"))
    else if (pc == "VR") {
      // give up the victim's share; what that frees is taken at once (E2)
      val x = me.n
      if (POOLS == "stack" and s.nodes.get(x).cnt == 1) {
        // the last share: keep the node, not push it; its pair is freed (K2)
        val b = s.nodes.get(x).vw.b
        val s1 = { ...s, nodes: s.nodes.setBy(x, nd => { ...nd, cnt: 0 }) }
        val s2 = if (PAIR_AT_FREE and b != NIL) freeBlock(s1, b) else s1
        alloc(s2, p, { ...me, n: NIL, ntok: 0, sk: me.key, dret: "D4", hold: x })
      } else {
        val s1 = release(s, x)
        alloc(s1, p, { ...me, n: NIL, ntok: 0, sk: me.key, dret: "D4" })
      }
    }

    // ---- pop a node from the pool of height nh (POOLS = "stack") ----
    else if (pc == "N1") {
      val top = s.fhd.get(me.nh)
      if (top == NIL) noNode(s, p, me)
      else s.upd(p, { ...me, pc: "N2", nlo: top, nhi: s.fhc.get(me.nh) })
    }
    else if (pc == "N2") {
      val nx = nextOf(s.nodes.get(me.nlo))
      s.flt(not(okPool(nx)), "a free node's next is not a pool node")
       .upd(p, { ...me, pc: "N3", nnx: if (okPool(nx)) nx else NIL })
    }
    else if (pc == "N3")
      if (s.fhd.get(me.nh) == me.nlo and (not(POOL_GEN) or s.fhc.get(me.nh) == me.nhi))
        gotNode({ ...s, fhd: s.fhd.set(me.nh, me.nnx), fhc: s.fhc.set(me.nh, me.nhi + 1) }
                  .flt(not(s.nodes.get(me.nlo).free), "popped a node in use"),
                p, { ...me, nlo: NIL, nnx: NIL }, me.nlo, me.nret)
      else s.upd(p, { ...me, pc: "N1" })
    else if (pc == "D2")
      if (me.ul == 0)
        s.upd(p, { ...me, pc: "D3" })
      else {
        val x = link(s, me.n, me.ul)
        if (x.m) s.upd(p, { ...me, ul: me.ul - 1 })
        else setLink(s, me.n, me.ul, x.s, true).upd(p, { ...me, ul: me.ul - 1 })
      }
    else if (pc == "D3") {
      val x = link(s, me.n, 0)
      if (sameLink(x, me.fcw))
        { ...(if (PAIR_AT_FREE) setLink(s, me.n, 0, x.s, true)
              else freeBlock(setLink(s, me.n, 0, x.s, true), s.nodes.get(me.n).vw.b)),
          spec: s.spec.set(me.key, 0) }
          .upd(p, cleanup(me, "D4"))
      else if (x.m)
        finish(s, p, me, "absent")                    // another remove won
      else
        s.upd(p, search(me, "D1"))                    // successor changed: again
    }
    else if (pc == "D4")
      finish(if (COUNT_FREE) release(s, me.n) else retire(s, me.n), p, me, "ok")
    // without V1 the level 0 mark is the removal (D2, D3 above) and the value
    // block is freed with the node


    else s.flt(true, "bad pc")
  }

  pure def observe(s: State): State =
    { ...s, procs: s.procs.keys().mapBy(q => {
        val m = s.procs.get(q)
        if (m.pc == "idle" or m.pc == "end" or m.pc == "crashed") m
        else { ...m, seen: m.seen.union(Set(s.spec.get(m.key))),
                     ends: if (m.ev) m.ends.union(Set(endNow(s))) else m.ends,
                     always: m.always.filter(k => s.spec.get(k) != 0),
                     sseen: m.sseen.keys().mapBy(k => m.sseen.get(k).union(Set(s.spec.get(k)))) } }) }

  var s: State

  // next initial node after i (-1 = head) present at level l
  pure def nextInit(i: int, l: int): int =
    minOf(0.to(N0 - 1).filter(j => j > i and HEIGHTS[j] > l), NIL)

  action init = {
    s' = {
      nodes: 0.to(POOLN).mapBy(x =>
        if (x == HEAD)
          { tok: 0, key: -INF, vw: VW0, cnt: 0, free: false, fnx: NIL, fcn: 0,
            nx: range(0, MAXH).foldl(List(), (a, l) => a.append({ s: nextInit(-1, l), m: false, g: 0 })) }
        else if (x < N0)
          // no inserter share: only a remover will give it up
          { tok: x + 1, key: INIT[x], vw: { b: x, t: x + 1, d: false }, cnt: 1, free: false,
            fnx: NIL, fcn: 0,
            nx: range(0, MAXH).foldl(List(), (a, l) =>
              a.append({ s: if (l < HEIGHTS[x]) nextInit(x, l) else NIL, m: false, g: x + 1 })) }
        else
          // free nodes are on their height's stack in index order
          { tok: 0, key: 0, cnt: 0, free: true, fnx: nextFree(x), fcn: 0,
            vw: if (ALIAS == "vword") { b: nextFree(x), t: 0, d: false } else VW0,
            nx: if (ALIAS == "link") rep(MAXH, L0).replaceAt(0, { s: nextFree(x), m: false, g: 0 })
                else rep(MAXH, L0) }),
      blocks: 0.to(BLOCKS - 1).mapBy(b =>
        if (b < N0) { key: INIT[b], v: 50 + b, free: false } else { key: 0, v: 90 + b, free: true }),
      tok: N0 + 1,
      spec: KEYS.mapBy(k => {
        val at = 0.to(N0 - 1).filter(q => INIT[q] == k)
        if (at == Set()) 0 else 50 + minOf(at, 0) }),
      procs: PIDS.mapBy(p => IDLE),
      faults: Set(),
      late: false,
      refused: false,
      nomem: false,
      fhd: HTS.mapBy(h => nextFree0(h)),
      fhc: HTS.mapBy(h => 0),
    }
  }

  // the first free node of height h, and the free node after x of its height
  pure def nextFree0(h: int): int = minOf(POOL.filter(q => q >= N0 and HEIGHTS[q] == h), NIL)
  pure def nextFree(x: int): int = minOf(POOL.filter(q => q > x and HEIGHTS[q] == HEIGHTS[x]), NIL)

  // a process that has finished its script or died
  pure def stopped(pc: str): bool = pc == "end" or pc == "crashed"

  val quiescent = PIDS.forall(p => stopped(s.procs.get(p).pc))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      all {
        not(stopped(s.procs.get(p).pc)),
        s' = observe(advance(s, p)),
      }
    },
    // a crash: the process dies inside a call and never takes another step.
    // What it has written stays; what it holds is never given back.
    {
      nondet p = oneOf(PIDS)
      all {
        CRASHABLE.contains(p),
        not(stopped(s.procs.get(p).pc)),
        s.procs.get(p).pc != "idle",
        s' = s.upd(p, { ...s.procs.get(p), pc: "crashed" }),
      }
    },
    all { quiescent, s' = s },
  }

  // ---- properties -----------------------------------------------------

  // the nodes reachable from the head at level l, and where the walk ended
  // (NIL unless there is a cycle)
  pure def walkFrom(ns: int -> Node, l: int): { out: List[int], at: int } =
    range(0, POOLN + 1).foldl({ out: List(), at: ns.get(HEAD).nx[l].s }, (acc, i) =>
      if (acc.at == NIL) acc
      else { out: acc.out.append(acc.at), at: ns.get(acc.at).nx[l].s })

  def walk(l: int): List[int] = walkFrom(s.nodes, l).out
  def onLevel(l: int, x: int): bool = walk(l).indices().exists(i => walk(l)[i] == x)
  def live(x: int): bool = not(s.nodes.get(x).nx[0].m) and not(s.nodes.get(x).vw.d)
  def valOf(x: int): int = s.blocks.get(s.nodes.get(x).vw.b).v

  val noFault = s.faults == Set()

  val noCycle = LEVELS.forall(l => walkFrom(s.nodes, l).at == NIL)

  // no level reaches a free node, or a node too short for that level
  val noDangling = LEVELS.forall(l => walk(l).foldl(true, (a, x) =>
    a and not(s.nodes.get(x).free) and HEIGHTS[x] > l))

  // keys never fall along a level, and two nodes with the same key are
  // never both live
  val sorted = LEVELS.forall(l => {
    val w = walk(l)
    w.indices().filter(i => i > 0).forall(i => {
      val a = s.nodes.get(w[i - 1])
      val b = s.nodes.get(w[i])
      a.key < b.key or (a.key == b.key and (not(live(w[i - 1])) or not(live(w[i])))) })
  })

  // the live nodes at level 0 are exactly the ghost map
  val matchesSpec = KEYS.forall(k => {
    val vals = walk(0).foldl(Set(), (a, x) =>
      if (live(x) and s.nodes.get(x).key == k) a.union(Set(valOf(x))) else a)
    vals == (if (s.spec.get(k) == 0) Set() else Set(s.spec.get(k))) })

  // a live node on an upper level is also on level 0
  val towersOk = LEVELS.forall(l => l == 0 or
    walk(l).foldl(true, (a, x) => a and (not(live(x)) or onLevel(0, x))))

  // What a crashed process may leave behind: the node it was inserting or
  // removing (it holds a share of the count, S6), that node's pair, and the
  // pair it had filled for an add or put.  Nothing else.
  def crashedProcs: Set[int] = PIDS.filter(p => s.procs.get(p).pc == "crashed")
  def heldNodes: Set[int] =
    crashedProcs.map(p => s.procs.get(p).n).union(crashedProcs.map(p => s.procs.get(p).hold))
      .filter(x => x != NIL)
  def heldBlocks: Set[int] =
    crashedProcs.map(p => s.procs.get(p).mb).filter(b => b != NIL)
      .union(heldNodes.map(x => s.nodes.get(x).vw.b).filter(b => b != NIL))
  def linked0: Set[int] = walk(0).foldl(Set(), (a, x) => a.union(Set(x)))
  def pairsOf(xs: Set[int]): Set[int] = xs.map(x => s.nodes.get(x).vw.b)

  // at quiescence every node in use is linked at level 0, no level still
  // links a removed node, and the pairs in use are exactly theirs, except
  // for what a crashed process held.  Without crashes this is exact.
  val noLeak = quiescent implies and {
    POOL.filter(x => not(s.nodes.get(x).free)).exclude(linked0).subseteq(heldNodes),
    LEVELS.forall(l => walk(l).foldl(true, (a, x) => a and (live(x) or heldNodes.contains(x)))),
    0.to(BLOCKS - 1).filter(b => not(s.blocks.get(b).free)).exclude(pairsOf(linked0))
      .subseteq(heldBlocks),
    // a linked node's pair is never free
    pairsOf(linked0).forall(b => b != NIL and not(s.blocks.get(b).free)),
  }

  // an eviction kills a key that is no longer at the end (E1: not strict)
  val neverLateEvict = not(s.late)
  // an eviction happens
  val neverEvict = PIDS.forall(p => s.procs.get(p).pc != "VR")
  // a full skiplist refuses a key (E3)
  val neverRefuse = not(s.refused)
  // an eviction frees nothing usable, so the call returns SH_ERR_NOMEM
  val neverNomem = not(s.nomem)

  // a scan restarts after it has returned a key (R1)
  val neverScanRestart = PIDS.forall(p => {
    val m = s.procs.get(p)
    not(m.scan and m.pc == "F0" and m.rset != Set())
  })

  // a crash leaves something behind at quiescence (witness)
  val neverCrashLeak = not(quiescent and
    (POOL.exists(x => not(s.nodes.get(x).free) and not(linked0.contains(x))) or
     LEVELS.exists(l => walk(l).foldl(false, (a, x) => a or not(live(x))))))

  // each pool's stack holds exactly the free nodes of its height, once each
  val poolOk = POOLS != "stack" or HTS.forall(h => {
    val w = poolWalk(s, h)
    w.ok and w.out.foldl(Set(), (a, x) => a.union(Set(x))) ==
             POOL.filter(x => s.nodes.get(x).free and HEIGHTS[x] == h)
  })

  val safety = and { noFault, noCycle, noDangling, sorted, matchesSpec, towersOk, noLeak, poolOk }

  // Lock-freedom.  The scripts are finite, so a lock-free protocol ends every
  // execution with every process finished or dead, whatever the scheduling:
  // fairness is asked only of the system as a whole, never of a process, so
  // a process that waits for another (one that is paused or has died) fails
  // it.  A violation is a cycle of steps, or a state where every step left
  // changes nothing.
  temporal progress = weakFair(step, s) implies eventually(quiescent)

  // Witnesses, expected to be VIOLATED: they show the interesting states
  // are reachable.
  val neverQuiet = not(quiescent)
  // a node is reused while a search still holds it as pred
  val neverRecycledUnder = PIDS.forall(p => {
    val m = s.procs.get(p)
    not(m.pc.in(Set("F2", "F3", "F4", "F5", "F6", "FU")) and m.pred != HEAD and
        s.nodes.get(m.pred).tok != m.ptok)
  })
  // a get copies a value block that has been freed and reused (V3)
  val neverBlockReused = PIDS.forall(p => {
    val m = s.procs.get(p)
    not(m.pc == "G5" and s.nodes.get(m.fn).vw != m.rvw)
  })
  // a search reads a key from a pair (K1)
  val neverPairRead = PIDS.forall(p => s.procs.get(p).pc != "FK3")
  // an add or put finds a dead node with its key and helps mark it (V4)
  val neverHelp = PIDS.forall(p => s.procs.get(p).pc != "H3")
  // an inserter has linked an upper level of a node that is already marked
  val neverLateLink = POOL.forall(x =>
    not(s.nodes.get(x).nx[0].m and
        LEVELS.exists(l => l > 0 and onLevel(l, x)) and
        PIDS.exists(p => s.procs.get(p).n == x and s.procs.get(p).pc == "A6")))
}

// -*- mode: Bluespec; -*-
//
// Quint model of the libshr shared_q lock-free queue.
//
// What is modelled (function names refer to src/shared_q.c, src/shared_int.c):
//
//   shr_q_add_wait     enq_gate_blk -> alloc_idx_slots -> fifo_add | lifo_add
//                      -> AFA(COUNT) -> deq_release_gate
//   shr_q_remove_wait  deq_gate_blk -> deq (fifo_remove | lifo_remove)
//                      -> AFS(COUNT) -> enq_release_gate
//   alloc_idx_slots    realloc_pooled_mem (free node list) then alloc_new_data
//   add_end            Michael-Scott style append, generation tagged
//   remove_front       DWCAS on (head, head counter)
//   remove_top         DWCAS on (STACK_HEAD, STACK_HD_CNT)
//
// Granularity: every read or write of shared memory is its own atomic step,
// so every interleaving of those accesses is explored.  A DWCAS, CAS, AFA
// and a semaphore operation are each one step.  When TORN is true, a plain
// two-word struct copy of a DWORD is two steps (low word, then high word).
//
// What is abstracted away:
//
//   - data slots: an item is just its id, stored in the node's value word;
//     the power-of-two bucket allocator for data is not modelled
//   - extents / mremap growth: the array is one fixed pool of NODES nodes
//   - events, signals, timestamps, CoDel expiry, vectors
//   - memory ordering: steps are sequentially consistent (x86 TSO is not
//     modelled either; all shared writes here are plain stores or LOCKed)
//
module shared_q {

  const NP: int        // number of producer processes
  const NC: int        // number of consumer processes
  const ITEMS: int     // items added by each producer
  const NODES: int     // size of the node pool (slots 1..NODES)
  const MAXDEPTH: int  // initial value of ENQ_SEM
  const LIFO: bool     // adaptive LIFO enabled (FLAG_LIFO_ON_LEVEL)
  const LEVEL: int     // array[LEVEL]: depth at which adds go to the stack
  const TORN: bool     // model two-word struct reads as two steps

  type Node = { next: int, gen: int, value: int }
  type DW = { lo: int, hi: int }

  type Proc = {
    pc: str,
    list: str,    // list add_end / remove_front is operating on: "Q" or "F"
    ret: str,     // caller of the current subroutine
    slot: int,    // node being added
    gen: int,     // generation: head counter for removes, new id for adds
    ref: int,     // node expected at the head / top
    nxt: int,     // next pointer read from a node, or DATA_ALLOC read
    tl: int,      // tail_before.low  (stack_before.low in lifo_add)
    th: int,      // tail_before.high (stack_before.high in lifo_add)
    al: int,      // tail_after.low
    ah: int,      // tail_after.high
    data: int,    // item id read from the node about to be removed
    owns: int,    // node this process has exclusive ownership of (0 = none)
    sent: int,    // producer: number of completed add calls
  }

  type State = {
    nodes: int -> Node,
    heads: str -> DW,     // (HEAD, HEAD_CNT) and (FREE_HEAD, FREE_HD_CNT)
    tails: str -> DW,     // (TAIL, TAIL_CNT) and (FREE_TAIL, FREE_TL_CNT)
    stack: DW,            // (STACK_HEAD, STACK_HD_CNT)
    idCntr: int,          // ID_CNTR
    alloc: int,           // DATA_ALLOC, in units of nodes
    count: int,           // COUNT
    deqSem: int,          // DEQ_SEM
    enqSem: int,          // ENQ_SEM
    procs: int -> Proc,
    // ---- history / ghost state, not read by the algorithm ----
    removed: List[int],   // item ids in the order their removal took effect
    dropped: Set[int],    // item ids whose add returned SH_ERR_NOMEM
    emptySeen: bool,      // a consumer holding a DEQ_SEM token saw "empty"
    fault: str,           // first memory-safety / assert violation, "" if none
  }

  pure val PRODUCERS = 0.to(NP - 1)
  pure val CONSUMERS = NP.to(NP + NC - 1)
  pure val PIDS = 0.to(NP + NC - 1)

  // alloc_new_data stores the slot count (IDX_SIZE) in the first word of a
  // newly carved node; as a "next" pointer that is an index below HDR_END
  pure val JUNK = -1

  pure val ZERO: Node = { next: 0, gen: 0, value: 0 }

  pure val IDLE: Proc = {
    pc: "", list: "", ret: "", slot: 0, gen: 0, ref: 0, nxt: 0,
    tl: 0, th: 0, al: 0, ah: 0, data: 0, owns: 0, sent: 0,
  }

  pure def itemId(p: int, k: int): int = (p + 1) * 100 + k + 1
  pure def producerOf(id: int): int = id / 100

  pure val ALL_ITEMS: Set[int] =
    tuples(PRODUCERS, 0.to(ITEMS - 1)).map(t => itemId(t._1, t._2))

  pure def bad(i: int): bool = or { i < 1, i > NODES }

  // read a node; an out of range index reads as zeroes (and is a fault)
  pure def nd(s: State, i: int): Node = if (bad(i)) ZERO else s.nodes.get(i)

  pure def flt(s: State, cond: bool, msg: str): State =
    if (cond and s.fault == "") { ...s, fault: msg } else s

  pure def upd(s: State, p: int, m: Proc): State =
    { ...s, procs: s.procs.set(p, m) }

  // top of the retry loop in deq(); the STACK_HEAD read is skipped when LIFO
  // is off because the stack is then always empty
  pure val DEQ_TOP = if (LIFO) "D1" else "D2"

  // remove_front returned 0
  pure def rfFail(me: Proc): Proc =
    if (me.ret == "A") { ...me, pc: "A1" } else { ...me, pc: DEQ_TOP }

  // remove_front returned ref
  pure def rfDone(me: Proc): Proc =
    if (me.ret == "A") { ...me, pc: "A4" }
    else { ...me, pc: "AE1", list: "F", slot: me.ref }

  // add_end returned
  pure def aeDone(me: Proc): Proc =
    if (me.ret == "E") { ...me, pc: "E3" } else { ...me, pc: "D7" }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    and {
      pc != "done",
      pc == "E0" implies s.enqSem > 0,   // sem_wait( ENQ_SEM )
      pc == "D0" implies s.deqSem > 0,   // sem_wait( DEQ_SEM )
    }
  }

  // one atomic step of process p
  pure def advance(s: State, p: int): State = {
    val me = s.procs.get(p)
    val pc = me.pc
    val hd = s.heads.get(if (me.list == "") "Q" else me.list)
    val tlv = s.tails.get(if (me.list == "") "Q" else me.list)

    // ================= shr_q_add_wait =================
    if (pc == "E0")
      // enq_gate_blk: sem_wait( ENQ_SEM )
      { ...s, enqSem: s.enqSem - 1 }.upd(p, { ...me, pc: "A1", ret: "A", list: "F" })

    // ---- alloc_idx_slots / realloc_pooled_mem ----
    else if (pc == "A1")
      // gen = array[ FREE_HD_CNT ]
      s.upd(p, { ...me, pc: "A2", gen: s.heads.get("F").hi })
    else if (pc == "A2")
      // node_alloc = array[ FREE_HEAD ]
      s.upd(p, { ...me, pc: "A3", ref: s.heads.get("F").lo })
    else if (pc == "A3")
      // while ( node_alloc != array[ FREE_TAIL ] )
      if (me.ref == s.tails.get("F").lo) s.upd(p, { ...me, pc: "N1" })
      else s.upd(p, { ...me, pc: "RF1" })
    else if (pc == "A4")
      // memset( &array[ node_alloc ], 0, IDX_SIZE )
      { ...s, nodes: s.nodes.set(me.ref, ZERO) }
        .upd(p, { ...me, pc: "E1", slot: me.ref })

    // ---- alloc_new_data ----
    else if (pc == "N1")
      // node_alloc = array[ DATA_ALLOC ]
      s.upd(p, { ...me, pc: "N2", nxt: s.alloc })
    else if (pc == "N2")
      if (me.nxt > NODES)
        // SH_ERR_NOMEM: enq_release_gate, add fails
        { ...s, enqSem: s.enqSem + 1,
          dropped: s.dropped.union(Set(itemId(p, me.sent))) }
          .upd(p, { ...IDLE, sent: me.sent + 1,
                    pc: if (me.sent + 1 == ITEMS) "done" else "E0" })
      else if (s.alloc == me.nxt)
        // CAS( &array[ DATA_ALLOC ], &node_alloc, alloc_end ) succeeded;
        // array[ node_alloc ] = slots
        { ...s, alloc: me.nxt + 1,
          nodes: s.nodes.set(me.nxt, { ...s.nodes.get(me.nxt), next: JUNK }) }
          .upd(p, { ...me, pc: "E1", slot: me.nxt, owns: me.nxt })
      else
        s.upd(p, { ...me, pc: "N1" })

    // ---- enq_data ----
    else if (pc == "E1")
      // array[ node + VALUE_OFFSET ] = data_slot
      { ...s, nodes: s.nodes.set(me.slot,
                { ...s.nodes.get(me.slot), value: itemId(p, me.sent) }) }
        .upd(p, { ...me, ret: "E", list: "Q", pc: if (LIFO) "E2" else "AE1" })
    else if (pc == "E2")
      // if ( is_adaptive_lifo( array ) && ( array[ COUNT ] >= array[ LEVEL ] ) )
      s.upd(p, { ...me, pc: if (s.count >= LEVEL) "L1" else "AE1" })

    // ---- lifo_add ----
    else if (pc == "L1")
      // array[ slot ] = array[ STACK_HEAD ]
      { ...s, nodes: s.nodes.set(me.slot,
                { ...s.nodes.get(me.slot), next: s.stack.lo }) }
        .upd(p, { ...me, pc: "L2", tl: s.stack.lo })
    else if (pc == "L2")
      // array[ slot + 1 ] = array[ STACK_HD_CNT ]
      { ...s, nodes: s.nodes.set(me.slot,
                { ...s.nodes.get(me.slot), gen: s.stack.hi }) }
        .upd(p, { ...me, pc: "L3", th: s.stack.hi })
    else if (pc == "L3")
      // DWCAS( &array[ STACK_HEAD ], &stack_before, stack_after )
      if (s.stack == { lo: me.tl, hi: me.th })
        { ...s, stack: { lo: me.slot, hi: me.th + 1 } }
          .upd(p, { ...me, pc: "E3", owns: 0 })
      else
        s.upd(p, { ...me, pc: "L1" })

    // ---- post link ----
    else if (pc == "E3")
      // AFA( &array[ COUNT ], 1 )
      { ...s, count: s.count + 1 }.upd(p, { ...me, pc: "E4" })
    else if (pc == "E4")
      // deq_release_gate: sem_post( DEQ_SEM )
      { ...s, deqSem: s.deqSem + 1 }
        .upd(p, { ...IDLE, sent: me.sent + 1,
                  pc: if (me.sent + 1 == ITEMS) "done" else "E0" })

    // ================= remove_front( list, ref, gen ) =================
    else if (pc == "RF1")
      // if ( ref >= BASE && ref != array[ tail ] )
      if (bad(me.ref) or me.ref == tlv.lo) s.upd(p, rfFail(me))
      else s.upd(p, { ...me, pc: "RF2" })
    else if (pc == "RF2")
      // after.low = array[ ref ]
      s.upd(p, { ...me, pc: "RF3", nxt: s.nd(me.ref).next })
    else if (pc == "RF3")
      // DWCAS( &array[ head ], &before, after )
      if (hd == { lo: me.ref, hi: me.gen })
        { ...s, heads: s.heads.set(me.list, { lo: me.nxt, hi: me.gen + 1 }),
          removed: if (me.list == "Q") s.removed.append(me.data) else s.removed }
          .upd(p, { ...me, pc: "RF4", owns: me.ref })
      else
        s.upd(p, rfFail(me))
    else if (pc == "RF4")
      // memset( &array[ ref ], 0, 2 << SZ_SHIFT )
      { ...s, nodes: s.nodes.set(me.ref, { ...s.nodes.get(me.ref), next: 0, gen: 0 }) }
        .upd(p, rfDone(me))

    // ================= add_end( list, slot ) =================
    else if (pc == "AE1")
      // gen = AFA( &array[ ID_CNTR ], 1 )
      { ...s, idCntr: s.idCntr + 1 }.upd(p, { ...me, pc: "AE2", gen: s.idCntr })
    else if (pc == "AE2")
      // array[ slot ] = slot
      { ...s, nodes: s.nodes.set(me.slot, { ...s.nodes.get(me.slot), next: me.slot }) }
        .upd(p, { ...me, pc: "AE3" })
    else if (pc == "AE3")
      // array[ slot + 1 ] = gen
      { ...s, nodes: s.nodes.set(me.slot, { ...s.nodes.get(me.slot), gen: me.gen }) }
        .upd(p, { ...me, pc: "AE4" })
    else if (pc == "AE4")
      // DWORD tail_before = *( (DWORD *) &array[ tail ] )
      if (TORN) s.upd(p, { ...me, pc: "AE4h", tl: tlv.lo })
      else s.upd(p, { ...me, pc: "AE5", tl: tlv.lo, th: tlv.hi })
    else if (pc == "AE4h")
      s.upd(p, { ...me, pc: "AE5", th: tlv.hi })
    else if (pc == "AE5")
      // if ( tail_before.low == array[ next ] )
      s.flt(bad(me.tl), "add_end: tail_before.low is not a node")
        .upd(p, { ...me, pc: if (me.tl == s.nd(me.tl).next) "AE6" else "AE7" })
    else if (pc == "AE6")
      // DWCAS( &array[ next ], &tail_before, next_after )
      if (not(bad(me.tl)) and s.nd(me.tl).next == me.tl and s.nd(me.tl).gen == me.th)
        { ...s, nodes: s.nodes.set(me.tl,
                  { ...s.nodes.get(me.tl), next: me.slot, gen: me.gen }) }
          .upd(p, { ...me, pc: "AE6b", owns: 0 })
      else
        s.upd(p, { ...me, pc: "AE4" })
    else if (pc == "AE6b")
      // DWCAS( &array[ tail ], &tail_before, next_after ); return
      val s2 = if (tlv == { lo: me.tl, hi: me.th })
                 { ...s, tails: s.tails.set(me.list, { lo: me.slot, hi: me.gen }) }
               else s
      s2.upd(p, aeDone(me))
    else if (pc == "AE7")
      // DWORD tail_after = *( (DWORD*) &array[ next ] )
      if (TORN) s.upd(p, { ...me, pc: "AE7h", al: s.nd(me.tl).next })
      else s.upd(p, { ...me, pc: "AE8", al: s.nd(me.tl).next, ah: s.nd(me.tl).gen })
    else if (pc == "AE7h")
      s.upd(p, { ...me, pc: "AE8", ah: s.nd(me.tl).gen })
    else if (pc == "AE8")
      // DWCAS( &array[ tail ], &tail_before, tail_after )
      val s2 = if (tlv == { lo: me.tl, hi: me.th })
                 { ...s, tails: s.tails.set(me.list, { lo: me.al, hi: me.ah }) }
               else s
      s2.upd(p, { ...me, pc: "AE4" })

    // ================= shr_q_remove_wait =================
    else if (pc == "D0")
      // deq_gate_blk: sem_wait( DEQ_SEM )
      { ...s, deqSem: s.deqSem - 1 }
        .upd(p, { ...me, pc: DEQ_TOP, ret: "D", list: "Q" })

    // ---- deq ----
    else if (pc == "D1")
      // if ( array[ STACK_HEAD ] == 0 )
      s.upd(p, { ...me, pc: if (s.stack.lo == 0) "D2" else "LR1" })
    else if (pc == "D2")
      // long head = array[ HEAD ]
      s.upd(p, { ...me, pc: "D3", ref: s.heads.get("Q").lo })
    else if (pc == "D3")
      // if ( head == array[ TAIL ] ) return item;  -- SH_ERR_EMPTY
      // the caller then does deq_release_gate and returns SH_ERR_EMPTY
      if (me.ref == s.tails.get("Q").lo)
        { ...s, emptySeen: true, deqSem: s.deqSem + 1 }.upd(p, { ...IDLE, pc: "D0" })
      else
        s.upd(p, { ...me, pc: "F1" })

    // ---- fifo_remove ----
    else if (pc == "F1")
      // gen = array[ HEAD_CNT ]
      s.upd(p, { ...me, pc: "F2", gen: s.heads.get("Q").hi })
    else if (pc == "F2")
      // head = array[ HEAD ]
      s.upd(p, { ...me, pc: "F3", ref: s.heads.get("Q").lo })
    else if (pc == "F3")
      // if ( head == array[ TAIL ] ) return 0
      s.upd(p, { ...me, pc: if (me.ref == s.tails.get("Q").lo) DEQ_TOP else "F4" })
    else if (pc == "F4")
      // next_item: next = array[ slot ]; 0 or below HDR_END => return 0
      val n = s.nd(me.ref).next
      s.flt(bad(me.ref), "next_item: head is not a node")
        .upd(p, { ...me, nxt: n, pc: if (n <= 0) DEQ_TOP else "F5" })
    else if (pc == "F5")
      // return array[ next + VALUE_OFFSET ]
      val v = s.nd(me.nxt).value
      s.flt(bad(me.nxt), "next_item: next is not a node")
        .upd(p, { ...me, data: v, pc: if (v == 0) DEQ_TOP else "RF1" })

    // ---- lifo_remove ----
    else if (pc == "LR1")
      // gen = array[ STACK_HD_CNT ]
      s.upd(p, { ...me, pc: "LR2", gen: s.stack.hi })
    else if (pc == "LR2")
      // top = array[ STACK_HEAD ]
      s.upd(p, { ...me, pc: "LR3", ref: s.stack.lo })
    else if (pc == "LR3")
      // if ( top == 0 ) return 0
      // insure_in_range( q, top ) -- assert( slot > 0 )
      // data_slot = array[ top + VALUE_OFFSET ]
      val v = s.nd(me.ref).value
      if (me.ref == 0) s.upd(p, { ...me, pc: "D1" })
      else s.upd(p, { ...me, data: v, pc: if (v == 0) "D1" else "RT1" })

    // ---- remove_top ----
    else if (pc == "RT1")
      // top >= HDR_END && top == array[ STACK_HEAD ]
      s.upd(p, { ...me, pc: if (bad(me.ref) or me.ref != s.stack.lo) "D1" else "RT2" })
    else if (pc == "RT2")
      // gen == array[ STACK_HD_CNT ]
      s.upd(p, { ...me, pc: if (me.gen != s.stack.hi) "D1" else "RT3" })
    else if (pc == "RT3")
      // after.low = array[ top ]
      s.upd(p, { ...me, pc: "RT4", nxt: s.nd(me.ref).next })
    else if (pc == "RT4")
      // DWCAS( &array[ STACK_HEAD ], &before, after )
      if (s.stack == { lo: me.ref, hi: me.gen })
        { ...s, stack: { lo: me.nxt, hi: me.gen + 1 },
          removed: s.removed.append(me.data) }
          .upd(p, { ...me, pc: "RT5", owns: me.ref })
      else
        s.upd(p, { ...me, pc: "D1" })
    else if (pc == "RT5")
      // memset( &array[ top ], 0, 2 << SZ_SHIFT ); then free the node
      { ...s, nodes: s.nodes.set(me.ref, { ...s.nodes.get(me.ref), next: 0, gen: 0 }) }
        .upd(p, { ...me, pc: "AE1", list: "F", slot: me.ref })

    // ---- post_process_deq ----
    else if (pc == "D7")
      // AFS( &array[ COUNT ], 1 )
      { ...s, count: s.count - 1 }.upd(p, { ...me, pc: "D8" })
    else if (pc == "D8")
      // enq_release_gate: sem_post( ENQ_SEM )
      { ...s, enqSem: s.enqSem + 1 }.upd(p, { ...IDLE, pc: "D0" })

    else s
  }

  // ====================== state machine ======================

  var s: State

  // shr_q_create: init_data_allocator primes the free list with node 1,
  // format_as_queue primes the item queue with node 2 (the event queue,
  // which would take a node in between, is not modelled)
  action init = {
    s' = {
      nodes: 0.to(NODES).mapBy(i =>
        if (i == 1) { next: 1, gen: 0, value: 0 }
        else if (i == 2) { next: 2, gen: 1, value: 0 }
        else ZERO),
      heads: Map("F" -> { lo: 1, hi: 0 }, "Q" -> { lo: 2, hi: 1 }),
      tails: Map("F" -> { lo: 1, hi: 0 }, "Q" -> { lo: 2, hi: 1 }),
      stack: { lo: 0, hi: 0 },
      idCntr: 2,
      alloc: 3,
      count: 0,
      deqSem: 0,
      enqSem: MAXDEPTH,
      procs: PIDS.mapBy(p =>
        { ...IDLE, pc: if (p < NP) (if (ITEMS > 0) "E0" else "done") else "D0" }),
      removed: [],
      dropped: Set(),
      emptySeen: false,
      fault: "",
    }
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    {
      nondet p = oneOf(PIDS)
      all { canStep(s, p), s' = advance(s, p) }
    },
    // stutter once nothing can move, so the end state is not a deadlock
    all { quiescent, s' = s },
  }

  // ====================== properties ======================

  // follow next pointers from start.  A list ends at a node pointing to
  // itself (selfEnd), the stack ends at 0.
  pure def chain(st: State, start: int, selfEnd: bool)
      : { members: Set[int], fin: bool, ok: bool, cur: int } =
    0.to(NODES).fold(
      { members: Set(), fin: false, ok: true, cur: start },
      (a, i) =>
        if (a.fin or not(a.ok)) a
        else if (not(selfEnd) and a.cur == 0) { ...a, fin: true }
        else if (bad(a.cur) or a.members.contains(a.cur)) { ...a, ok: false }
        else {
          val n = st.nodes.get(a.cur).next
          val m = a.members.union(Set(a.cur))
          if (selfEnd and n == a.cur) { ...a, members: m, fin: true }
          else { ...a, members: m, cur: n }
        })

  val qChain = chain(s, s.heads.get("Q").lo, true)
  val fChain = chain(s, s.heads.get("F").lo, true)
  val sChain = chain(s, s.stack.lo, false)
  val owned = PIDS.map(p => s.procs.get(p).owns).exclude(Set(0))
  val removedSet = s.removed.foldl(Set(), (acc, x) => acc.union(Set(x)))

  /// No out-of-range dereference and no assert() would fire.
  val noFault = s.fault == ""

  /// Both lists are well-formed chains ending in a self-pointing node, and
  /// the head never overtakes the tail.
  val listsWellFormed = and {
    qChain.ok, qChain.fin, qChain.members.contains(s.tails.get("Q").lo),
    fChain.ok, fChain.fin, fChain.members.contains(s.tails.get("F").lo),
    sChain.ok, sChain.fin,
  }

  /// A node is in at most one place: item queue, stack, free list, or held
  /// by exactly one process.  Violations mean double allocation / ABA.
  val nodesExclusive = and {
    qChain.members.intersect(fChain.members) == Set(),
    qChain.members.intersect(sChain.members) == Set(),
    fChain.members.intersect(sChain.members) == Set(),
    owned.intersect(qChain.members.union(fChain.members).union(sChain.members)) == Set(),
    PIDS.forall(p => PIDS.forall(q =>
      (p < q and s.procs.get(p).owns != 0)
        implies s.procs.get(p).owns != s.procs.get(q).owns)),
  }

  /// No item is removed twice, and only items actually added are removed.
  val noDuplicates = and {
    s.removed.length() == size(removedSet),
    removedSet.subseteq(ALL_ITEMS),
  }

  /// Once everything has stopped, every added item has been removed.
  val noLoss = quiescent implies and {
    removedSet == ALL_ITEMS.exclude(s.dropped),
    s.deqSem == 0,
    s.count == 0,
  }

  /// Items from one producer are removed in the order they were added.
  /// (Meaningful only for the pure FIFO configuration.)
  val fifoOrder = s.removed.indices().forall(i => s.removed.indices().forall(j =>
    (i < j and producerOf(s.removed[i]) == producerOf(s.removed[j]))
      implies s.removed[i] < s.removed[j]))

  /// A remove call that got past the DEQ_SEM gate always finds an item:
  /// shr_q_remove_wait never returns SH_ERR_EMPTY.
  val noSpuriousEmpty = not(s.emptySeen)

  /// The depth limit is respected and the counters stay in range.
  val countersInRange = and {
    s.count >= 0, s.deqSem >= 0, s.enqSem >= 0,
    s.enqSem <= MAXDEPTH,
    s.count <= MAXDEPTH,
  }

  /// The node pool is large enough that no add fails with SH_ERR_NOMEM.
  val noNomem = s.dropped == Set()

  val safety = and {
    noFault, listsWellFormed, nodesExclusive, noDuplicates, noLoss, countersInRange,
  }

  val fifoSafety = and { safety, fifoOrder, noSpuriousEmpty }

  // everything except fifoOrder, for the adaptive LIFO configurations
  val lifoSafety = and {
    noFault, listsWellFormed, nodesExclusive, noDuplicates, noLoss, countersInRange,
    noSpuriousEmpty,
  }
}

// ---------------------------------------------------------------------------
// Configurations
// ---------------------------------------------------------------------------

// 2 producers x 2 items, 2 consumers, pure FIFO
module fifo_2p2c {
  import shared_q(NP = 2, NC = 2, ITEMS = 2, NODES = 8, MAXDEPTH = 4,
                  LIFO = false, LEVEL = 0, TORN = true).*
}

// smallest interesting FIFO instance, for exhaustive checking
module fifo_small {
  import shared_q(NP = 2, NC = 2, ITEMS = 1, NODES = 6, MAXDEPTH = 2,
                  LIFO = false, LEVEL = 0, TORN = true).*
}

// 1 producer, 2 consumers: exercises node recycling through the free list
module fifo_1p2c {
  import shared_q(NP = 1, NC = 2, ITEMS = 3, NODES = 6, MAXDEPTH = 3,
                  LIFO = false, LEVEL = 0, TORN = true).*
}

// depth limit below the number of producers: producers block on ENQ_SEM
module fifo_depth2 {
  import shared_q(NP = 3, NC = 1, ITEMS = 1, NODES = 7, MAXDEPTH = 2,
                  LIFO = false, LEVEL = 0, TORN = true).*
}

// node pool too small: adds fail with SH_ERR_NOMEM
module fifo_nomem {
  import shared_q(NP = 2, NC = 1, ITEMS = 2, NODES = 3, MAXDEPTH = 4,
                  LIFO = false, LEVEL = 0, TORN = true).*
}

// adaptive LIFO: adds go to the stack once COUNT >= 1
module lifo_2p2c {
  import shared_q(NP = 2, NC = 2, ITEMS = 2, NODES = 8, MAXDEPTH = 4,
                  LIFO = true, LEVEL = 1, TORN = true).*
}

module lifo_small {
  import shared_q(NP = 2, NC = 2, ITEMS = 1, NODES = 6, MAXDEPTH = 2,
                  LIFO = true, LEVEL = 1, TORN = true).*
}

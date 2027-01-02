// -*- mode: Bluespec; -*-
//
// Quint model of a process that dies inside a queue call.
//
// FIXED = false is the protocol of src/shared_q.c (0.20.1): ENQ_SEM and
// DEQ_SEM are exact counts of room and of items, and COUNT is a third one,
// each changed in its own step.  A process killed between two of the steps
// leaves them apart for good.
//
// FIXED = true is a protocol in which only the list counts:
//
//   C1  every item node carries a sequence number, one more than its
//       predecessor's, written before the DWCAS that links it.  HEAD_CNT goes
//       up by one per remove and so is the sequence number of the dummy node.
//       depth = seq(last node) - HEAD_CNT; there is no COUNT to go wrong
//   C2  an add tests its own sequence number against HEAD_CNT before linking
//   C3  a remove looks at the list, never at a semaphore, to see if there is
//       an item, and moves on a TAIL that a dead writer left one node behind.
//       "Empty" is believed only if (HEAD, HEAD_CNT) is unchanged after it:
//       the node HEAD named may have been removed, reused and be the last
//       node of a queue that is not empty.  And it must be that node that is
//       the last: TAIL is read again to look behind it, and if it has been
//       moved on by then (SAME) it names an item
//   C4  the semaphores only wake sleepers.  A call takes a token if there is
//       one and then looks at the list whether it got one or not; a woken
//       process looks again.  The token must be taken before the look: taken
//       after a success (LATE), it may be the one posted for a sleeper
//   C5  a sleeper wakes now and then on its own (TIMER), as the process that
//       should have woken it may be dead
//
// A remove for which there is no memory (FAILS) leaves the item on the list and
// returns, here for good.  The token that it may have taken was posted for the
// item, so it is posted again (GIVEBACK), or another that sleeps would not be
// woken.  That the item it looked at was the first is queue_reserve_wm.qnt's.
//
// Each access to shared memory is one step.  Nodes are reused at once (the
// free list itself is in shared_q.qnt), so a sequence number read from a node
// that has been reused is covered.  Sequentially consistent; FIFO only.
//
module queue_crash {

  const NP: int               // producers 0..NP-1
  const NC: int               // consumers
  const ITEMS: int            // items per producer
  const NODES: int            // node pool, slot 1 is the first dummy
  const MAXDEPTH: int
  const CRASHABLE: Set[int]   // processes that may die at any point
  const FIXED: bool
  const TIMER: bool           // C5
  const HELP: bool            // C3, second half
  const RECHECK: bool         // C3, last part
  const SAME: bool            // C3: a TAIL that is no longer HEAD's node is not "empty"
  const LATE: bool            // C4 broken: token taken after the list operation
  const FAILS: Set[int]       // consumers that may find no memory for an item
  const GIVEBACK: bool        // and then post the token they took

  type Node = { next: int, gen: int, value: int, seq: int }
  type DW = { lo: int, hi: int }
  type Proc = { pc: str, slot: int, ref: int, gen: int, nxt: int, data: int,
                seq: int, sent: int, woken: bool, last: int, lgen: int,
                tok: bool }        // holds a DEQ_SEM token; kept for FAILS only
  type State = {
    nodes: int -> Node, head: DW, tail: DW, free: Set[int], id: int,
    count: int, deqSem: int, enqSem: int, procs: int -> Proc,
    // ghosts
    linked: Set[int], removed: List[int], crashed: bool, bad: bool,
  }

  pure val PIDS = 0.to(NP + NC - 1)
  pure val IDLE: Proc = { pc: "", slot: 0, ref: 0, gen: 0, nxt: 0, data: 0,
                          seq: 0, sent: 0, woken: false, last: 0, lgen: 0, tok: false }
  pure def itemId(p: int, k: int): int = (p + 1) * 100 + k

  pure def upd(s: State, p: int, m: Proc): State = { ...s, procs: s.procs.set(p, m) }
  pure def depth(s: State): int = size(s.linked) - s.removed.length()

  pure def start(p: int, sent: int): Proc =
    { ...IDLE, sent: sent,
      pc: if (p >= NP) (if (not(FIXED)) "R0" else if (LATE) "r1" else "r0")
          else if (sent == ITEMS) "done" else if (not(FIXED)) "W0" else if (LATE) "w1" else "w0" }

  pure def canStep(s: State, p: int): bool = {
    val pc = s.procs.get(p).pc
    // a timed wake that would find nothing to do is left out, so that
    // "quiescent" below means what it says
    and {
      pc != "done", pc != "dead",
      pc == "W0" implies s.enqSem > 0,
      pc == "R0" implies s.deqSem > 0,
      pc == "wz" implies or { s.enqSem > 0, TIMER and s.crashed and depth(s) < MAXDEPTH },
      pc == "rz" implies or { s.deqSem > 0, TIMER and s.crashed and depth(s) > 0 },
      (pc == "W1" or pc == "w1") implies s.free != Set(),
    }
  }

  pure def alloc(s: State, p: int, pcAfter: str): State = {
    val me = s.procs.get(p)
    val n = s.free.fold(NODES + 1, (a, x) => if (x < a) x else a)
    { ...s, free: s.free.exclude(Set(n)), id: s.id + 1,
      nodes: s.nodes.set(n, { next: n, gen: s.id, value: itemId(p, me.sent), seq: 0 }) }
      .upd(p, { ...me, pc: pcAfter, slot: n, seq: 0 })
  }

  pure def advance(s: State, p: int): State = {
    val me = s.procs.get(p)
    val pc = me.pc
    val rn = s.nodes.get(me.ref)

    // ---------------- add ----------------
    if (pc == "W0") { ...s, enqSem: s.enqSem - 1 }.upd(p, { ...me, pc: "W1" })
    else if (pc == "w0")   // C4: sem_trywait
      { ...s, enqSem: if (s.enqSem > 0) s.enqSem - 1 else 0 }.upd(p, { ...me, pc: "w1" })
    else if (pc == "W1") s.alloc(p, "a1")
    else if (pc == "w1") s.alloc(p, "a1")
    else if (pc == "a1")   // tail_before
      s.upd(p, { ...me, pc: "a2", ref: s.tail.lo, gen: s.tail.hi })
    else if (pc == "a2")   // is it the last node?
      s.upd(p, { ...me, nxt: rn.next, data: rn.gen,
                 pc: if (rn.next != me.ref) "h1" else if (FIXED) "a3" else "a5" })
    else if (pc == "h1")   // help the tail on
      { ...s, tail: if (s.tail == { lo: me.ref, hi: me.gen }) { lo: me.nxt, hi: me.data }
                    else s.tail }.upd(p, { ...me, pc: "a1" })
    else if (pc == "a3")   // C1: own seq from the predecessor's
      { ...s, nodes: s.nodes.set(me.slot, { ...s.nodes.get(me.slot), seq: rn.seq + 1 }) }
        .upd(p, { ...me, pc: "a4", seq: rn.seq + 1 })
    else if (pc == "a4")   // C2: seq - HEAD_CNT > MAX_DEPTH: full
      if (me.seq - s.head.hi > MAXDEPTH)
        // seq may come from a reused node; only a tail that has not moved
        // makes "full" true
        (if (s.tail == { lo: me.ref, hi: me.gen })
           { ...s, free: s.free.union(Set(me.slot)) }.upd(p, { ...me, pc: "wz", slot: 0 })
         else s.upd(p, { ...me, pc: "a1" }))
      else s.upd(p, { ...me, pc: "a5" })
    else if (pc == "a5")   // the linking DWCAS
      if (rn.next == me.ref and rn.gen == me.gen)
        { ...s, linked: s.linked.union(Set(itemId(p, me.sent))),
          nodes: s.nodes.set(me.ref, { ...rn, next: me.slot, gen: s.nodes.get(me.slot).gen }) }
          .upd(p, { ...me, pc: "a6" })
      else s.upd(p, { ...me, pc: "a1" })
    else if (pc == "a6")
      { ...s, tail: if (s.tail == { lo: me.ref, hi: me.gen })
                      { lo: me.slot, hi: s.nodes.get(me.slot).gen } else s.tail }
        .upd(p, { ...me, pc: if (FIXED) "a8" else "a7" })
    else if (pc == "a7") { ...s, count: s.count + 1 }.upd(p, { ...me, pc: "a8" })
    else if (pc == "a8")
      { ...s, deqSem: s.deqSem + 1 }
        .upd(p, if (LATE and not(me.woken)) { ...me, pc: "a9" } else start(p, me.sent + 1))
    else if (pc == "a9")   // LATE only
      { ...s, enqSem: if (s.enqSem > 0) s.enqSem - 1 else 0 }.upd(p, start(p, me.sent + 1))
    else if (pc == "wz")   // C4, C5: asleep on ENQ_SEM
      if (s.enqSem > 0) { ...s, enqSem: s.enqSem - 1 }.upd(p, { ...me, pc: "w1", woken: true })
      else s.upd(p, { ...me, pc: "w1", woken: false })

    // ---------------- remove ----------------
    else if (pc == "R0") { ...s, deqSem: s.deqSem - 1 }.upd(p, { ...me, pc: "r1" })
    else if (pc == "r0")   // C4: sem_trywait
      { ...s, deqSem: if (s.deqSem > 0) s.deqSem - 1 else 0 }
        .upd(p, { ...me, pc: "r1", tok: FAILS.contains(p) and s.deqSem > 0 })
    // seq is a ghost here: the least depth seen while HEAD was this
    else if (pc == "r1")
      s.upd(p, { ...me, pc: "r2", ref: s.head.lo, gen: s.head.hi, seq: depth(s), last: 0, lgen: 0 })
    else if (pc == "r2")
      if (me.ref == s.tail.lo)
        s.upd(p, { ...me, pc: if (not(FIXED)) "rE" else if (HELP) "t1" else "t5" })
      else s.upd(p, { ...me, pc: "r3" })
    else if (pc == "t1")   // C3: HEAD == TAIL.  help_tail reads TAIL again
      s.upd(p, { ...me, last: s.tail.lo, lgen: s.tail.hi,
                 pc: if (SAME and s.tail.lo != me.ref) "r1" else "t3" })
    else if (pc == "t3") { // is a node linked behind it?
      val n = s.nodes.get(me.last)
      s.upd(p, { ...me, nxt: n.next, data: n.gen, seq: if (depth(s) < me.seq) depth(s) else me.seq,
                 pc: if (n.next == me.last) "t5" else if (n.next == 0) "r1" else "t4" })
    }
    else if (pc == "t5")   // C3: has HEAD moved?
      if (RECHECK and s.head != { lo: me.ref, hi: me.gen }) s.upd(p, { ...me, pc: "r1" })
      else { ...s, bad: s.bad or me.seq > 0 }.upd(p, { ...me, pc: "rE" })
    else if (pc == "t4")
      { ...s, tail: if (s.tail == { lo: me.last, hi: me.lgen }) { lo: me.nxt, hi: me.data }
                    else s.tail }.upd(p, { ...me, pc: "r1" })
    else if (pc == "rE")   // found nothing
      if (FIXED) s.upd(p, { ...me, pc: "rz", woken: false })
      else { ...s, deqSem: s.deqSem + 1 }.upd(p, start(p, 0))
    else if (pc == "r3")
      s.upd(p, { ...me, nxt: rn.next, pc: if (rn.next == 0 or rn.next == me.ref) "r1" else "r4" })
    else if (pc == "r4") s.upd(p, { ...me, data: s.nodes.get(me.nxt).value, pc: "r5" })
    else if (pc == "r5")   // DWCAS on (HEAD, HEAD_CNT)
      if (s.head == { lo: me.ref, hi: me.gen })
        { ...s, head: { lo: me.nxt, hi: me.gen + 1 }, removed: s.removed.append(me.data) }
          .upd(p, { ...me, pc: "r6" })
      else s.upd(p, { ...me, pc: "r1" })
    else if (pc == "r6")
      { ...s, free: s.free.union(Set(me.ref)),
        nodes: s.nodes.set(me.ref, { next: 0, gen: 0, value: 0, seq: 0 }) }
        .upd(p, { ...me, pc: if (FIXED) "r8" else "r7" })
    else if (pc == "r7") { ...s, count: s.count - 1 }.upd(p, { ...me, pc: "r8" })
    else if (pc == "r8")
      { ...s, enqSem: s.enqSem + 1 }
        .upd(p, if (LATE and not(me.woken)) { ...me, pc: "r9" } else start(p, 0))
    else if (pc == "r9")   // LATE only
      { ...s, deqSem: if (s.deqSem > 0) s.deqSem - 1 else 0 }.upd(p, start(p, 0))
    else if (pc == "rz")
      if (s.deqSem > 0) { ...s, deqSem: s.deqSem - 1 }.upd(p, { ...me, pc: "r1", woken: true, tok: FAILS.contains(p) })
      else s.upd(p, { ...me, pc: "r1", woken: false, tok: false })
    else if (pc == "rn")   // SH_ERR_NOMEM: the item is still there for another
      { ...s, deqSem: if (me.tok and GIVEBACK) s.deqSem + 1 else s.deqSem }
        .upd(p, { ...IDLE, pc: "done" })
    else s
  }

  var s: State

  action init = s' = {
    nodes: 1.to(NODES).mapBy(i => if (i == 1) { next: 1, gen: 1, value: 0, seq: 1 }
                                  else { next: 0, gen: 0, value: 0, seq: 0 }),
    head: { lo: 1, hi: 1 }, tail: { lo: 1, hi: 1 }, free: 2.to(NODES), id: 2,
    count: 0, deqSem: 0, enqSem: MAXDEPTH, procs: PIDS.mapBy(p => start(p, 0)),
    linked: Set(), removed: [], crashed: false, bad: false,
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))
  val mayDie = PIDS.filter(p => and { CRASHABLE.contains(p),
    s.procs.get(p).pc != "done", s.procs.get(p).pc != "dead" })

  action step = any {
    { nondet p = oneOf(PIDS)
      all { canStep(s, p), s' = advance(s, p) } },
    { nondet p = oneOf(PIDS)
      all { mayDie.contains(p),
            s' = { ...s, crashed: true }.upd(p, { ...s.procs.get(p), pc: "dead" }) } },
    { nondet p = oneOf(PIDS)
      val me = s.procs.get(p)
      all { FAILS.contains(p), me.pc == "r5", s.head == { lo: me.ref, hi: me.gen },
            s' = s.upd(p, { ...me, pc: "rn" }) } },
    all { quiescent, s' = s },
  }

  // ---------------- properties ----------------

  val removedSet = s.removed.foldl(Set(), (a, x) => a.union(Set(x)))
  val alive = (NP).to(NP + NC - 1).exists(p =>
    not(Set("dead", "done").contains(s.procs.get(p).pc)))

  /// What shr_q_count returns: C1, one more if TAIL is a node behind.
  val counted =
    if (FIXED) {
      val t = s.nodes.get(s.tail.lo)
      t.seq + (if (t.next == s.tail.lo) 0 else 1) - s.head.hi
    } else s.count

  /// An item is removed at most once, and only if it was linked.
  val noDuplicates = and {
    s.removed.length() == size(removedSet), removedSet.subseteq(s.linked) }

  /// When nothing moves and a consumer lives, no item is left on the list.
  val noStrand = (quiescent and alive) implies depth(s) == 0

  /// When nothing moves, the count is the number of items on the list.
  val countRight = quiescent implies counted == depth(s)

  /// The same, at every moment.
  val countExact = counted == depth(s)

  /// When nothing moves, a live producer is not shut out of a queue with room.
  val noLostRoom = quiescent implies PIDS.forall(p =>
    (p < NP and Set("W0", "wz").contains(s.procs.get(p).pc)) implies depth(s) >= MAXDEPTH)

  /// A remove that finds the queue empty is right.
  val noFalseEmpty = not(s.bad)

  val depthLimit = depth(s) <= MAXDEPTH

  val oldSafety = and { noDuplicates, noStrand, countRight, noLostRoom, depthLimit }
  val safety = and { oldSafety, countExact, noFalseEmpty }

  // to see that a configuration reaches what it is for
  val neverLagged = not(and { quiescent, s.nodes.get(s.tail.lo).next != s.tail.lo })
  val neverNoMemory = not(quiescent and FAILS.exists(p => s.procs.get(p).pc == "done"))
  val neverSurplus = not(and { quiescent, FIXED, s.deqSem > depth(s) })
}

// ---- today's protocol ----
module old_nocrash {
  import queue_crash(NP = 2, NC = 2, ITEMS = 1, NODES = 6, MAXDEPTH = 2,
    CRASHABLE = Set(), FIXED = false, TIMER = false, HELP = false, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module old_writer_dies {
  import queue_crash(NP = 2, NC = 1, ITEMS = 1, NODES = 5, MAXDEPTH = 2,
    CRASHABLE = Set(0), FIXED = false, TIMER = false, HELP = false, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module old_reader_dies {
  import queue_crash(NP = 1, NC = 2, ITEMS = 2, NODES = 5, MAXDEPTH = 2,
    CRASHABLE = Set(1), FIXED = false, TIMER = false, HELP = false, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module old_room {
  import queue_crash(NP = 2, NC = 1, ITEMS = 1, NODES = 5, MAXDEPTH = 1,
    CRASHABLE = Set(0), FIXED = false, TIMER = false, HELP = false, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }

// ---- the candidate; no timer without a crash, so a lost wake-up shows ----
module new_nocrash {
  import queue_crash(NP = 2, NC = 2, ITEMS = 1, NODES = 5, MAXDEPTH = 1,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module new_nocrash_reuse {
  import queue_crash(NP = 2, NC = 1, ITEMS = 2, NODES = 4, MAXDEPTH = 1,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module new_writer_dies {
  import queue_crash(NP = 2, NC = 1, ITEMS = 2, NODES = 5, MAXDEPTH = 1,
    CRASHABLE = Set(0), FIXED = true, TIMER = true, HELP = true, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module new_reader_dies {
  import queue_crash(NP = 1, NC = 2, ITEMS = 3, NODES = 5, MAXDEPTH = 2,
    CRASHABLE = Set(1), FIXED = true, TIMER = true, HELP = true, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module new_both_die {
  import queue_crash(NP = 2, NC = 2, ITEMS = 1, NODES = 6, MAXDEPTH = 1,
    CRASHABLE = Set(0, 2), FIXED = true, TIMER = true, HELP = true, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }

module new_nocrash_2readers {
  import queue_crash(NP = 1, NC = 2, ITEMS = 3, NODES = 4, MAXDEPTH = 2,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }

// one of the two consumers may find no memory for an item
module new_no_memory {
  import queue_crash(NP = 1, NC = 2, ITEMS = 2, NODES = 4, MAXDEPTH = 2,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = true,
    FAILS = Set(1), GIVEBACK = true).* }
module new_no_memory_2writers {
  import queue_crash(NP = 2, NC = 2, ITEMS = 1, NODES = 5, MAXDEPTH = 1,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = true,
    FAILS = Set(2), GIVEBACK = true).* }

// ---- one rule removed ----
// it keeps the token
module new_no_memory_keeps {
  import queue_crash(NP = 1, NC = 2, ITEMS = 2, NODES = 4, MAXDEPTH = 2,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = true,
    FAILS = Set(1), GIVEBACK = false).* }
module new_no_recheck {
  import queue_crash(NP = 1, NC = 2, ITEMS = 3, NODES = 4, MAXDEPTH = 2,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = false, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module new_no_help {
  import queue_crash(NP = 2, NC = 1, ITEMS = 1, NODES = 5, MAXDEPTH = 2,
    CRASHABLE = Set(0), FIXED = true, TIMER = true, HELP = false, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module new_no_timer {
  import queue_crash(NP = 2, NC = 1, ITEMS = 1, NODES = 5, MAXDEPTH = 2,
    CRASHABLE = Set(0), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = true, FAILS = Set(), GIVEBACK = true).* }
module new_token_late {
  import queue_crash(NP = 2, NC = 1, ITEMS = 2, NODES = 4, MAXDEPTH = 1,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = true, SAME = true, FAILS = Set(), GIVEBACK = true).* }
// 0.21.4: "empty" from another node than the one HEAD named
module new_other_node {
  import queue_crash(NP = 1, NC = 1, ITEMS = 1, NODES = 3, MAXDEPTH = 2,
    CRASHABLE = Set(), FIXED = true, TIMER = false, HELP = true, RECHECK = true, LATE = false, SAME = false, FAILS = Set(), GIVEBACK = true).* }

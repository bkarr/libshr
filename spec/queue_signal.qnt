// -*- mode: Bluespec; -*-
//
// Which add tells the listener (shr_q_listen, SQ_EVNT_NONEMPTY) that the queue
// is no longer empty, in src/shared_q.c.
//
// An add links its item and only then looks whether the queue was empty.
// 0.20.1 asked a counter, in one atomic step; since 0.21.0 there is none, and
// the add asks the list.  The rules:
//
//   N1  an add to the item queue counts the items AHEAD of its own: its
//       sequence number less HEAD_CNT, less one.  Items behind it, and the
//       stack, do not count
//   N2  a push on the stack counts the items it was pushed on and, if there
//       were none, those of the item queue
//   N3  HEAD_CNT is read at least as new as the link (a full fence on ARM)
//
// The listener is the consumer: it takes items until it finds none, and then
// sleeps until a signal comes.  Signals queue, as real time signals do, and
// one too many only makes it look again.
//
//   noSleeper   at rest, it is not asleep with an item on the queue
//
// The list operations are atomic here: queue_crash.qnt has their steps.
//
module queue_signal {

  const NP: int            // producers
  const ITEMS: int         // per producer
  const STACK: Set[int]    // producers that push on the stack
  const RULE: str          // "depth": everything on the queue but one's own
                           // item; "both": N1, but counting the stack too;
                           // "ahead": N1 and N2
  const FENCE: bool        // N3; false: HEAD_CNT may be read as it was before

  type Proc = { pc: str, k: int, seq: int, below: int, old: int }
  type State = {
    headCnt: int, lastSeq: int, stack: int, signals: int,
    procs: int -> Proc, asleep: bool, extra: bool,
  }

  var s: State

  pure val PIDS = 0.to(NP - 1)
  pure def fifo(t: State): int = t.lastSeq - t.headCnt
  pure def depth(t: State): int = fifo(t) + t.stack

  action init = s' = {
    headCnt: 1, lastSeq: 1, stack: 0, signals: 0, asleep: false, extra: false,
    procs: PIDS.mapBy(p => { pc: "link", k: 0, seq: 0, below: 0, old: 1 }),
  }

  action link(p) = {
    val me = s.procs.get(p)
    all {
      me.pc == "link",
      s' = if (STACK.contains(p))
          { ...s, stack: s.stack + 1,
            procs: s.procs.set(p, { ...me, pc: "look", below: s.stack }) }
        else
          { ...s, lastSeq: s.lastSeq + 1,
            procs: s.procs.set(p, { ...me, pc: "look", seq: s.lastSeq + 1 }) },
    }
  }

  // items before one's own, as the add sees it; hc is HEAD_CNT as read
  pure def before(t: State, p: int, hc: int): int = {
    val me = t.procs.get(p)
    if (RULE == "depth") t.lastSeq - hc + t.stack - 1
    else if (STACK.contains(p)) (if (me.below > 0) me.below else t.lastSeq - hc)
    else me.seq - hc - 1 + (if (RULE == "both") t.stack else 0)
  }

  action look(p) = {
    val me = s.procs.get(p)
    // without N3 the value read may be any since this process last read it
    nondet hc = oneOf(if (FENCE) Set(s.headCnt) else me.old.to(s.headCnt))
    val tell = before(s, p, hc) <= 0
    all {
      me.pc == "look",
      s' = { ...s, signals: if (tell) s.signals + 1 else s.signals,
             procs: s.procs.set(p, { ...me, k: me.k + 1, old: hc,
                                     pc: if (me.k + 1 == ITEMS) "done" else "link" }) },
    }
  }

  // the listener: takes the stack first, sleeps when it finds nothing
  action take = all {
    not(s.asleep),
    s' = if (s.stack > 0) { ...s, stack: s.stack - 1 }
         else if (fifo(s) > 0) { ...s, headCnt: s.headCnt + 1 }
         else { ...s, asleep: true },
  }

  action wake = all {
    s.asleep, s.signals > 0,
    s' = { ...s, asleep: false, signals: s.signals - 1, extra: s.extra or depth(s) == 0 },
  }

  val quiescent = and {
    PIDS.forall(p => s.procs.get(p).pc == "done"), s.asleep, s.signals == 0 }

  action step = any {
    { nondet p = oneOf(PIDS) any { link(p), look(p) } },
    take, wake,
    all { quiescent, s' = s },
  }

  val noSleeper = quiescent implies depth(s) == 0
  val safety = noSleeper

  // must be violated: the listener is sometimes woken for nothing
  val neverExtra = not(s.extra)
}

module sig_now {
  import queue_signal(NP = 3, ITEMS = 2, STACK = Set(), RULE = "ahead", FENCE = true).* }
module sig_lifo {
  import queue_signal(NP = 3, ITEMS = 2, STACK = Set(1), RULE = "ahead", FENCE = true).* }
module sig_lifo2 {
  import queue_signal(NP = 4, ITEMS = 1, STACK = Set(1, 2), RULE = "ahead", FENCE = true).* }

// ---- 0.21.0, and one rule removed ----
module sig_0_21_0 {
  import queue_signal(NP = 2, ITEMS = 1, STACK = Set(), RULE = "depth", FENCE = true).* }
module sig_count_stack {
  import queue_signal(NP = 2, ITEMS = 1, STACK = Set(1), RULE = "both", FENCE = true).* }
module sig_no_fence {
  import queue_signal(NP = 2, ITEMS = 2, STACK = Set(), RULE = "ahead", FENCE = false).* }

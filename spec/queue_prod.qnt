// -*- mode: Bluespec; -*-
//
// Which waiting removes shr_q_prod ends (remove_item and shr_q_prod in
// src/shared_q.c).
//
//   P1  a remove that waits reads PRODS before it counts itself in CALL_BLOCKS,
//       and stops waiting once PRODS is no longer that (NOW).  So whoever
//       finds it in shr_q_call_count and then prods, ends its waiting
//   P2  it then puts a token in for the next one that waits
//   P3  a sleeper looks again every RECHECK_SEC (C5 in queue_crash.qnt).  A
//       call that began after the prod may take the token, find nothing and
//       sleep; the call that the prod was for then ends when it looks
//
// NOW = false is 0.21.4, which stopped waiting whenever PRODS was not 0: after
// one prod nothing waited on that queue any more.
//
// List operations are one step here, and memory is sequentially consistent:
// PRODS, CALL_BLOCKS and the semaphore are only changed by RMWs, and P1's read
// comes before one in the same process.
//
module queue_prod {

  const NC: int               // callers 0..NC-1
  const CALLS: int            // waiting removes each makes
  const ITEMS: int            // added by process NC
  const NPR: int              // prodders NC+1..: each reads the count of calls, then prods once
  const NOW: bool             // P1
  const FIRST: bool           // P1: PRODS is read before the call is counted
  const PASS: bool            // P2
  const TIMER: bool           // P3
  const ALL: bool             // no prod before every caller waits

  type Proc = { pc: str, k: int, mine: int, old: int }
  type State = {
    items: int, sem: int, prods: int, blocked: int, procs: int -> Proc,
    // ghosts
    counted: Set[(int, int)],     // calls that were counted by one who then prods
    owed: Set[(int, int)],        // and has done so
    early: bool,                  // a wait ended although nobody prodded meanwhile
  }

  pure val PIDS = 0.to(NC + NPR)
  pure val CALLERS = 0.to(NC - 1)
  pure def upd(s: State, p: int, m: Proc): State = { ...s, procs: s.procs.set(p, m) }
  pure def due(s: State, m: Proc): bool = if (NOW) s.prods != m.mine else s.prods != 0

  pure def ended(m: Proc): Proc =
    { pc: if (m.k + 1 == CALLS) "done" else "b0", k: m.k + 1, mine: 0, old: 0 }

  pure def canStep(s: State, p: int): bool = {
    val m = s.procs.get(p)
    and { m.pc != "done",
      // the timer only where it finds something, so that "quiescent" means it
      m.pc == "z" implies or { s.sem > 0, TIMER and (s.items > 0 or due(s, m)) },
      m.pc == "c0" implies or { not(ALL), s.blocked == NC } }
  }

  pure def advance(s: State, p: int): State = {
    val m = s.procs.get(p)
    val pc = m.pc
    val taken = if (s.sem > 0) s.sem - 1 else 0
    // ---------------- remove ----------------
    if (pc == "b0")
      if (FIRST) s.upd(p, { ...m, pc: "b1", mine: s.prods, old: s.prods })
      else { ...s, blocked: s.blocked + 1 }.upd(p, { ...m, pc: "b2", old: s.prods })
    else if (pc == "b1") { ...s, blocked: s.blocked + 1 }.upd(p, { ...m, pc: "t" })
    else if (pc == "b2") s.upd(p, { ...m, pc: "t", mine: s.prods })
    else if (pc == "t") { ...s, sem: taken }.upd(p, { ...m, pc: "l" })
    else if (pc == "l")
      if (s.items > 0) { ...s, items: s.items - 1 }.upd(p, { ...m, pc: "e" })
      else s.upd(p, { ...m, pc: "p" })
    else if (pc == "p")
      if (due(s, m))
        { ...s, early: s.early or s.prods == m.old, sem: if (PASS) s.sem + 1 else s.sem }
          .upd(p, { ...m, pc: "e" })
      else s.upd(p, { ...m, pc: "z" })
    else if (pc == "z") { ...s, sem: taken }.upd(p, { ...m, pc: "l" })
    else if (pc == "e") { ...s, blocked: s.blocked - 1 }.upd(p, ended(m))
    // ---------------- add ----------------
    else if (pc == "a0") { ...s, items: s.items + 1 }.upd(p, { ...m, pc: "a1" })
    else if (pc == "a1")
      { ...s, sem: s.sem + 1 }.upd(p, { ...m, pc: if (m.k + 1 == ITEMS) "done" else "a0", k: m.k + 1 })
    // ---------------- shr_q_call_count, shr_q_prod ----------------
    else if (pc == "c0")
      { ...s, counted: s.counted.union(CALLERS
          .filter(c => Set("b2", "t", "l", "p", "z").contains(s.procs.get(c).pc))
          .map(c => (c, s.procs.get(c).k))) }.upd(p, { ...m, pc: "c1" })
    else if (pc == "c1") { ...s, prods: s.prods + 1 }.upd(p, { ...m, pc: "c2" })
    else if (pc == "c2") { ...s, sem: s.sem + 1, owed: s.counted }.upd(p, { ...m, pc: "done" })
    else s
  }

  var s: State

  action init = s' = {
    items: 0, sem: 0, prods: 0, blocked: 0,
    procs: PIDS.mapBy(p => { k: 0, mine: 0, old: 0,
      pc: if (p < NC) "b0" else if (p > NC) "c0" else if (ITEMS > 0) "a0" else "done" }),
    counted: Set(), owed: Set(), early: false,
  }

  val quiescent = PIDS.forall(p => not(canStep(s, p)))

  action step = any {
    { nondet p = oneOf(PIDS)
      all { canStep(s, p), s' = advance(s, p) } },
    all { quiescent, s' = s },
  }

  /// A wait only ends without an item if somebody prodded during the call.
  val noEarlyEnd = not(s.early)
  /// When nothing moves, no call sleeps that was counted by one who then prodded.
  val allEnded = quiescent implies
    CALLERS.forall(c => s.procs.get(c).pc == "z" implies not(s.owed.contains((c, s.procs.get(c).k))))
  /// When nothing moves, nobody sleeps by an item.
  val noStrand = quiescent implies
    (s.items == 0 or CALLERS.forall(c => s.procs.get(c).pc != "z"))
  /// When nothing moves, the calls that are counted are those asleep.
  val countRight = quiescent implies
    s.blocked == CALLERS.filter(c => s.procs.get(c).pc == "z").size()

  val safety = and { noEarlyEnd, allEnded, noStrand, countRight }

  // must be violated, or the configuration shows nothing
  val neverWaitsAfter = not(quiescent and s.prods > 0 and CALLERS.exists(c => s.procs.get(c).pc == "z"))
}

module prod_now {
  import queue_prod(NC = 3, CALLS = 2, ITEMS = 1, NPR = 1, NOW = true, FIRST = true, PASS = true, TIMER = true, ALL = false).* }
module prod_twice {
  import queue_prod(NC = 2, CALLS = 2, ITEMS = 2, NPR = 2, NOW = true, FIRST = true, PASS = true, TIMER = true, ALL = false).* }
// all wait when the prod comes: P2 is enough without P3, so they end at once
module prod_chain {
  import queue_prod(NC = 3, CALLS = 1, ITEMS = 0, NPR = 1, NOW = true, FIRST = true, PASS = true, TIMER = false, ALL = true).* }
// ---- one rule removed ----
module prod_0_21_4 {
  import queue_prod(NC = 2, CALLS = 2, ITEMS = 0, NPR = 1, NOW = false, FIRST = true, PASS = true, TIMER = true, ALL = false).* }
module prod_read_late {
  import queue_prod(NC = 2, CALLS = 2, ITEMS = 0, NPR = 1, NOW = true, FIRST = false, PASS = true, TIMER = true, ALL = false).* }
module prod_no_timer {
  import queue_prod(NC = 2, CALLS = 2, ITEMS = 0, NPR = 1, NOW = true, FIRST = true, PASS = true, TIMER = false, ALL = false).* }
module prod_no_pass {
  import queue_prod(NC = 3, CALLS = 1, ITEMS = 0, NPR = 1, NOW = true, FIRST = true, PASS = false, TIMER = false, ALL = true).* }

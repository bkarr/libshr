// -*- mode: Bluespec; -*-
//
// Crashes in shared_skiplist_wm.qnt.  A crashable process may die at any
// point inside a call, including part way through the plain stores that
// reuse a node, which it makes one per step.  One process is crashable in
// each: with two, wsl_crash_put_reused passed 360M states without finishing.
// Two crashing at once are checked in shared_skiplist.qnt.  Expected to PASS
// `safety`.

// the remover and re-adder may die, part way through reusing node 0 for key 2, while gets of 1 and 2 read it
module wsl_crash_recycle_get {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_crash_recycle_get with one shared prefix
module wsl_crash_recycle_get_pairs {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// an add of a 2-level node, which may die, against its remove
module wsl_crash_add_remove {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_put_reused with the remover and re-adder crashable
module wsl_crash_put_reused {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the evicting add may die: after killing 1, or part way through reusing its node
module wsl_crash_evict {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a scan while the remover and re-adder may die part way through reusing the node
module wsl_crash_scan {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(1), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_reuse_pred with the remover and re-adder crashable
module wsl_crash_reuse_pred {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the remover may die after setting the dead flag, leaving the node for the add and put to help
module wsl_crash_put_dead {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// ---------------------------------------------------------------------
// The two read sites that may be plain without crashes, made plain with
// them.  Expected to PASS `safety` if crashes add no requirement.
// ---------------------------------------------------------------------

// wsl_crash_put_dead with "help" loads plain
module wsl_crash_put_dead_p_help {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1], PLAIN = Set("help"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_crash_add_remove with "own" loads plain
module wsl_crash_add_remove_p_own {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set("own"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_crash_recycle_get with "own" loads plain
module wsl_crash_recycle_get_p_own {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("own"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

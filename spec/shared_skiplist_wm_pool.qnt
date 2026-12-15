// -*- mode: Bluespec; -*-
//
// Node pools as lock-free stacks (POOLS = "stack") in shared_skiplist_wm.qnt,
// as in shared_skiplist_pool.qnt.  Expected to PASS `safety`, except the
// variants at the end.

// an add pops while another process pops the top and the next, and pushes the top back (ABA)
module wsl_pool_aba {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 1 }, { op: "remove", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 4, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a get and an add hold node 0 while it is removed and pushed
module wsl_pool_free_read {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "get", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the second process removes 1 (a push) and adds 2 (a pop) and may die
// anywhere, inside the push or between the pop's steps, while an add pops
// the same stack.  (The ABA setup with a crash did not finish: past 170M
// states after 2.5 hours.)
module wsl_pool_crash {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(1), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}


// a get holds node 0 while it is removed, pushed, popped and reused for key 2
module wsl_pool_recycle_get {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}


// a remove descends from a pred that is removed, pushed, popped and reused meanwhile
module wsl_pool_reuse_pred {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a put holds a node that is removed and reused for another key (V2)
module wsl_pool_put_reused {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}


// an add of a 2-level node against its remove
module wsl_pool_add_remove {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a full list: an add of 3 evicts 1 and reuses its node and pair while a get of 1 reads them
module wsl_pool_evict_low {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the victim is removed meanwhile: the evictor helps, then evicts the next
module wsl_pool_evict_dead {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the node a scan stands on is removed and reused for a key ahead of it
module wsl_pool_scan_reuse {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the remover and re-adder may die, part way through reusing node 0 for key 2, while gets of 1 and 2 read it
module wsl_pool_crash_recycle_get {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(0), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the evicting add may die: after killing 1, or part way through reusing its node
module wsl_pool_crash_evict {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(0), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// ---------------------------------------------------------------------
// Variants.  The first three are expected to FAIL `safety`; the last two
// show what may be plain or shared.
// ---------------------------------------------------------------------

// wsl_pool_aba with a pop that compares only the top, not the counter
module wsl_pool_no_gen {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 1 }, { op: "remove", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 4, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = false, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_pool_free_read with the free list kept in the value word
module wsl_pool_alias_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "get", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "vword").* from "./shared_skiplist_wm"
}

// wsl_pool_free_read with the free list kept in level 0's link
module wsl_pool_alias_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "get", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "link").* from "./shared_skiplist_wm"
}

// wsl_pool_aba with the pop's loads plain
module wsl_pool_p_pool {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 1 }, { op: "remove", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [], PLAIN = Set("pool"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 4, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_pool_recycle_get with the free list kept in level 0's link
module wsl_pool_alias_link_recycle {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "link").* from "./shared_skiplist_wm"
}

// The fix for wsl_pool_p_pool, expected to PASS: the pop's loads plain, as in
// lookup_freed_data, with ORDER_READS() after both words of the head
// wsl_pool_aba
module wsl_pool_or {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 1 }, { op: "remove", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [], PLAIN = Set("pool_or"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 4, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_pool_recycle_get
module wsl_pool_or_recycle_get {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("pool_or"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

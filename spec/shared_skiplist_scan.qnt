// -*- mode: Bluespec; -*-
//
// Range scans (rule R1 in shared_skiplist.qnt).  A scan's script entry is
// { op: "scan", key: lo, h: hi }.
//
// Expected to PASS `safety`.

// a scan of every key while another process adds 2 and removes 3; keys 1 and 4 stay throughout and must be returned
module sl_scan_change {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "add", key: 2, h: 1 }, { op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [1, 2, 1, 1], INIT = [1, 3, 4],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// the node a scan stands on is removed and reused for a key ahead of it, so the scan must restart past the last key it returned
module sl_scan_reuse {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// values change under a scan: puts replace both pairs, the second taking the block the first freed
module sl_scan_put {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a scan of [2, 3] while keys 1 and 4 around it are removed and 2 is replaced
module sl_scan_range {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 2, h: 3 }],
               [{ op: "remove", key: 1, h: 0 }, { op: "put", key: 2, h: 1 }, { op: "remove", key: 4, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1, 2, 1], INIT = [1, 2, 3, 4],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 5, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// sl_scan_reuse with one shared prefix: every hop reads a pair
module sl_scan_reuse_pairs {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// ---------------------------------------------------------------------
// Expected to FAIL `safety`.
// ---------------------------------------------------------------------

// R1: a scan that must restart begins again from lo
module sl_scan_no_resume {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = false,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// S3a: pred's link is not re-read, so a hop can follow a link to a node
// since reused for a later key, and skip key 3, present throughout
module sl_scan_no_validate_link {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3],
    CHECK_GEN = true, VALIDATE_LINK = false, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// ---------------------------------------------------------------------
// Crashes (CRASHABLE) under a scan.  Expected to PASS `safety`.
// ---------------------------------------------------------------------

// a scan while a remover and re-adder may die at any point; keys 1 and 3 stay throughout
module sl_crash_scan {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1, 1], INIT = [1, 2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(1),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a scan of a full list while an evicting add may die; the scanner may die too
module sl_crash_scan_evict {
  import shared_skiplist(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "add", key: 3, h: 1 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0, 1),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// -*- mode: Bluespec; -*-
//
// Eviction and range scans in shared_skiplist_wm.qnt.  Configurations,
// every load ordered, expected to PASS `safety`.  The variants with one
// read site plain are in shared_skiplist_wm_evict_variants.qnt.

// a full list: an add of 3 evicts 1 and reuses its node and pair while a get of 1 reads them
module wsl_evict_low {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the mirror: an add of 1 evicts 3 while a get of 3 reads it
module wsl_evict_high {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "high", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a scan while an add of 3 evicts 1 and reuses its node
module wsl_evict_scan {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "scan", key: 0, h: 9 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the victim is removed meanwhile: the evictor helps, then evicts the next
module wsl_evict_dead {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// the node a scan stands on is removed and reused for a key ahead of it
module wsl_scan_reuse {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a put replaces a pair under a scan, the other put taking the pair it freed
module wsl_scan_put {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse with one shared prefix: every hop reads a pair
module wsl_scan_reuse_pairs {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}


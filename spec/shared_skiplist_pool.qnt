// -*- mode: Bluespec; -*-
//
// Node pools as lock-free stacks (POOLS = "stack") in shared_skiplist.qnt.
// The first configurations are new interleavings of the pools; the rest
// are earlier configurations that free and reuse nodes, with stacks.
// Expected to PASS `safety`, except the variants at the end.

// an add pops while another process pops the top and the next, and pushes the top back (ABA)
module sl_pool_aba {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 1 }, { op: "remove", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a get and an add hold node 0 while it is removed and pushed
module sl_pool_free_read {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "get", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two pools: adds of each height while a remove frees a 2-level node
module sl_pool_heights {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 4, h: 2 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 2 }]],
    MAXH = 2, HEIGHTS = [2, 1, 2], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// the ABA setup with the second process crashable
module sl_pool_crash {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 1 }, { op: "remove", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(1),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a get holds a node while it is removed and reused for another key in the
// same place (the ABA that broke the owner-token design)
module sl_pool_recycle_get {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a removed node is reused for a key between pred and succ while an add
// still holds it as pred
module sl_pool_recycle {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 3, h: 1 }],
               [{ op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 4],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a remove of key 3 stops at node 0 on level 1 and descends from it while
// node 0 is removed and reused for key 2 (S3, pred's token)
module sl_pool_reuse_pred {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// an add of a tall node against its remove: the upper level race (S5, S6)
module sl_pool_add_remove {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// remove and re-add of a tall key while another add of the same key races
module sl_pool_readd {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 1, h: 2 }],
               [{ op: "add", key: 1, h: 2 }]],
    MAXH = 2, HEIGHTS = [2, 2, 2], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a put holds a node that is removed and reused for another key (V2)
module sl_pool_put_reused {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a remove of a 2-level key may die, perhaps leaving its node dead and linked; another process adds, reads and removes the key after it
module sl_pool_crash_remove {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "get", key: 1, h: 0 }, { op: "remove", key: 1, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// min end: an add of 4 and an add of 1 against one free slot; a get of 2, the first victim
module sl_pool_evict_low {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 4, h: 1 }],
               [{ op: "add", key: 1, h: 1 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two adds race to evict from a full list
module sl_pool_evict_two {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }], [{ op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// puts need pairs: a put of a present key and a put of a new one in a full list
module sl_pool_evict_put {
  import shared_skiplist(
    SCRIPTS = [[{ op: "put", key: 2, h: 1 }], [{ op: "get", key: 1, h: 0 }, { op: "put", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// an evictor may die at any point, e.g. after killing its victim and before unlinking it; the other evicts after it
module sl_pool_crash_evict {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "add", key: 4, h: 1 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// the node a scan stands on is removed and reused for a key ahead of it, so the scan must restart past the last key it returned
module sl_pool_scan_reuse {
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
    POOLS = "stack", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// ---------------------------------------------------------------------
// Variants, expected to FAIL `safety`.
// ---------------------------------------------------------------------

// sl_pool_aba with a pop that compares only the top, not the counter
module sl_pool_no_gen {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 5, h: 1 }],
               [{ op: "add", key: 2, h: 1 }, { op: "add", key: 3, h: 1 }, { op: "remove", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = false, ALIAS = "none").* from "./shared_skiplist"
}

// sl_pool_free_read with the free list kept in level 0's link
module sl_pool_alias_link {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "get", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "link").* from "./shared_skiplist"
}

// sl_pool_free_read with the free list kept in the value word
module sl_pool_alias_vword {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "get", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "stack", POOL_GEN = true, ALIAS = "vword").* from "./shared_skiplist"
}

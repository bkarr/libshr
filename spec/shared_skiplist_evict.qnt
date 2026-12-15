// -*- mode: Bluespec; -*-
//
// Eviction (rules E1 to E3 in shared_skiplist.qnt).  In each configuration
// the pools hold one node and one pair more than the initial keys, or none,
// so adds and puts must evict.
//
// Expected to PASS `safety`.

// min end: an add of 4 and an add of 1 against one free slot; a get of 2, the first victim
module sl_evict_low {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// max end: the mirror of sl_evict_low
module sl_evict_high {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "add", key: 4, h: 1 }, { op: "get", key: 3, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "high", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two adds race to evict from a full list
module sl_evict_two {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }], [{ op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// an add must evict while a remove kills the victim: it helps, then evicts the next
module sl_evict_dead {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// the only node freed is 2 levels high; the add of a 1-level key takes it (E2)
module sl_evict_height {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }], [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// puts need pairs: a put of a present key and a put of a new one in a full list
module sl_evict_put {
  import shared_skiplist(
    SCRIPTS = [[{ op: "put", key: 2, h: 1 }], [{ op: "get", key: 1, h: 0 }, { op: "put", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// admission: an add of 1, worse than every key, is refused; an add of 4 evicts 2
module sl_evict_admit {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }], [{ op: "add", key: 4, h: 1 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = true, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// ---------------------------------------------------------------------
// Expected to FAIL `safety`.
// ---------------------------------------------------------------------

// V2: the victim's token is not checked after reading its value word
module sl_evict_no_inc {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 4, h: 1 }],
               [{ op: "add", key: 1, h: 1 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = false, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// ---------------------------------------------------------------------
// Crashes (CRASHABLE) during eviction.  Expected to PASS `safety`.
// ---------------------------------------------------------------------

// an evictor may die at any point, e.g. after killing its victim and before unlinking it; the other evicts after it
module sl_crash_evict {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two adds evict from a full list and either may die
module sl_crash_evict_both {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }], [{ op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0, 1),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// an inserter of 1 may die still holding its share of the node; the evictions of 1 then free nothing
module sl_crash_evict_held {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "add", key: 3, h: 1 }, { op: "add", key: 4, h: 1 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0),
    EVICT = "low", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

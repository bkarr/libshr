// -*- mode: Bluespec; -*-
//
// More configurations, expected to PASS `safety`, of shared_skiplist.qnt:
// the second half of shared_skiplist_configs.qnt.  Quint builds every
// instance of a module in one string when it translates for TLC, and past
// about 15 instances of a model this size that fails silently (quint verify
// prints nothing after starting its server), so the configurations are split
// across two files.


// an add and a put of a key whose 2-level node is being removed: they
// meet it dead and help (V4)
module sl_put_dead {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// an add of 13 reads the key of node 11 while puts replace its pair and fill the freed pair with key 14 (K1)
module sl_pair_reuse {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 13, h: 1 }],
               [{ op: "put", key: 11, h: 1 }, { op: "put", key: 14, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 14],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 5, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a get of 12 passes node 11 after it dies, while a put of 13 takes a free pair (K2)
module sl_pair_dead {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 11, h: 0 }], [{ op: "put", key: 13, h: 1 }],
               [{ op: "get", key: 12, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 12, 13],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// sl_readd with every key sharing one prefix
module sl_readd_pairs {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 1, h: 2 }],
               [{ op: "add", key: 1, h: 2 }]],
    MAXH = 2, HEIGHTS = [2, 2, 2], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// sl_add_remove with every key sharing one prefix
module sl_add_remove_pairs {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// sl_recycle_get with every key sharing one prefix
module sl_recycle_get_pairs {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// sl_reuse_pred with every key sharing one prefix
module sl_reuse_pred_pairs {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// sl_put_dead with every key sharing one prefix
module sl_put_dead_pairs {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// sl_put_put with every key sharing one prefix
module sl_put_put_pairs {
  import shared_skiplist(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }], [{ op: "put", key: 1, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// an add of a 2-level node against its remove and a get; either may die
module sl_crash_add_remove {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0, 1),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a remove of a 2-level key may die, perhaps leaving its node dead and linked; another process adds, reads and removes the key after it
module sl_crash_remove {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two puts of an absent key and a get; either put may die
module sl_crash_put_put {
  import shared_skiplist(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }], [{ op: "put", key: 1, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0, 1),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two removes of one 2-level key and a get of the next; either remove may die
module sl_crash_remove_remove {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 2, h: 0 }], [{ op: "remove", key: 2, h: 0 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2, 1], INIT = [1, 2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0, 1),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a remove and re-add of a 2-level key, which may die, against another add of it
module sl_crash_readd {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 1, h: 2 }],
               [{ op: "add", key: 1, h: 2 }]],
    MAXH = 2, HEIGHTS = [2, 2, 2], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(0),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// -*- mode: Bluespec; -*-
//
// Configurations, expected to PASS `safety`, of shared_skiplist.qnt.  The model is kept alone in its file:
// Quint builds every instance of a module in one string when it translates
// for TLC, and past about 15 instances of a model this size that fails
// silently (quint verify prints nothing after starting its server), so the
// rest are in shared_skiplist_configs2.qnt.


// two adds of one key against a get
module sl_add_add {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 1, h: 2 }], [{ op: "add", key: 1, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// an add of a tall node against its remove: the upper level race (S5, S6)
module sl_add_remove {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a removed node is reused for a key between pred and succ while an add
// still holds it as pred
module sl_recycle {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a get holds a node while it is removed and reused for another key in the
// same place (the ABA that broke the owner-token design)
module sl_recycle_get {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two removes of one key, with helping unlinks at two levels
module sl_remove_remove {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 2, h: 0 }], [{ op: "remove", key: 2, h: 0 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2, 1], INIT = [1, 2, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a remove of key 3 stops at node 0 on level 1 and descends from it while
// node 0 is removed and reused for key 2 (S3, pred's token)
module sl_reuse_pred {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// adjacent removes and an insert between them (frozen links, S2, S4)
module sl_adjacent {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "remove", key: 3, h: 0 }],
               [{ op: "add", key: 2, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1, 1], INIT = [1, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// the same with every tower 2 levels high: large, bounded runs only
module sl_adjacent_large {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "remove", key: 3, h: 0 }],
               [{ op: "add", key: 2, h: 2 }]],
    MAXH = 2, HEIGHTS = [2, 2, 2], INIT = [1, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// remove and re-add of a tall key while another add of the same key races
module sl_readd {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a put of a present key against its remove and a get
module sl_put_remove {
  import shared_skiplist(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }],
               [{ op: "remove", key: 1, h: 0 }, { op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// two puts of an absent key: one inserts, the other loses the insert and
// replaces; a get watches
module sl_put_put {
  import shared_skiplist(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }], [{ op: "put", key: 1, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// a get copies a value block while puts free it and fill it again (V3; the
// skiplist form of the map's map_reuse)
module sl_value_reuse {
  import shared_skiplist(
    SCRIPTS = [[{ op: "get", key: 1, h: 0 }],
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

// a put holds a node that is removed and reused for another key (V2)
module sl_put_reused {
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
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

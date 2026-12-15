// -*- mode: Bluespec; -*-
//
// Variants, each with one rule removed and expected to FAIL `safety`, of shared_skiplist.qnt.  The model is kept alone in its file:
// Quint builds every instance of a module in one string when it translates
// for TLC, and past about 40 instances of a model this size that fails
// silently (quint verify prints nothing after starting its server).


module sl_no_gen {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = false, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

module sl_no_gen_pred {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 3, h: 1 }],
               [{ op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 4],
    CHECK_GEN = false, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

module sl_no_validate_link {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = false, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

module sl_no_validate_tok {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = false,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

module sl_no_cleanup {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = false, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

module sl_no_count {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = false, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

module sl_no_seek {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 1, h: 2 }],
               [{ op: "add", key: 1, h: 2 }]],
    MAXH = 2, HEIGHTS = [2, 2, 2], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = false,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// V1: the level 0 mark is the removal, so a put can land on a removed node
module sl_no_death {
  import shared_skiplist(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }],
               [{ op: "remove", key: 1, h: 0 }, { op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = false, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 2, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// V2: the put does not check the node's token after reading its value word
module sl_no_inc {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = false, VALIDATE_VALUE = true,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// V3: the get does not re-read the value word after copying
module sl_no_validate_value {
  import shared_skiplist(
    SCRIPTS = [[{ op: "get", key: 1, h: 0 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = false,
    BLOCKS = 3, PDIV = 1,
    VALIDATE_KEY = true, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// K1: the key read from a pair is not checked against the value word
module sl_no_validate_key {
  import shared_skiplist(
    SCRIPTS = [[{ op: "add", key: 13, h: 1 }],
               [{ op: "put", key: 11, h: 1 }, { op: "put", key: 14, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 14],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 5, PDIV = 10,
    VALIDATE_KEY = false, PAIR_AT_FREE = true, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

// K2: a remove frees the pair when the node dies
module sl_pair_at_death {
  import shared_skiplist(
    SCRIPTS = [[{ op: "remove", key: 11, h: 0 }], [{ op: "put", key: 13, h: 1 }],
               [{ op: "get", key: 12, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 12, 13],
    CHECK_GEN = true, VALIDATE_LINK = true, VALIDATE_TOK = true,
    LATE_CLEANUP = true, COUNT_FREE = true, SEEK_NODE = true,
    DEATH_IN_VALUE = true, CHECK_INC = true, VALIDATE_VALUE = true,
    BLOCKS = 4, PDIV = 10,
    VALIDATE_KEY = true, PAIR_AT_FREE = false, CRASHABLE = Set(),
    EVICT = "none", ADMIT = false, SCAN_RESUME = true,
    POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist"
}

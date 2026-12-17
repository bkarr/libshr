// -*- mode: Bluespec; -*-
//
// Configurations of shared_skiplist_wm.qnt.  The variants expected to fail
// are in shared_skiplist_wm_variants.qnt.  The model is kept alone in its
// file because Quint builds every instance of a module in one string when
// it translates for TLC, and past about 40 instances of this model it fails
// ("RangeError: Invalid string length", or with quint verify no output at
// all).

// ---------------------------------------------------------------------
// Configurations, every load ordered, both fences, high words first.
// Expected to PASS `safety`. 
// ---------------------------------------------------------------------

module wsl_recycle_get {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_recycle {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 3, h: 1 }],
               [{ op: "add", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 4], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 4, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_reuse_pred {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a put of a present key against its remove and a get
module wsl_put_remove {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }],
               [{ op: "remove", key: 1, h: 0 }, { op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// two puts of an absent key, and a get
module wsl_put_put {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }], [{ op: "put", key: 1, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a get copies a value block while puts free it and fill it again (V3)
module wsl_value_reuse {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "get", key: 1, h: 0 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a put holds a node that is removed and reused for another key (V2)
module wsl_put_reused {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// an add and a put meet a 2-level node being removed and help (V4)
module wsl_put_dead {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// an add of 13 reads the key of node 11 while puts replace its pair and refill the freed pair with key 14 (K1)
module wsl_pair_reuse {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 13, h: 1 }],
               [{ op: "put", key: 11, h: 1 }, { op: "put", key: 14, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 14], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 5, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// a get of 12 passes node 11 after it dies, while a put of 13 takes a free pair (K2)
module wsl_pair_dead {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 11, h: 0 }], [{ op: "put", key: 13, h: 1 }],
               [{ op: "get", key: 12, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 12, 13], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 4, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_recycle_get with every key sharing one prefix
module wsl_recycle_get_pairs {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_reuse_pred with every key sharing one prefix
module wsl_reuse_pred_pairs {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_put_reused with every key sharing one prefix
module wsl_put_reused_pairs {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

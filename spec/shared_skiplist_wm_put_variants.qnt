// -*- mode: Bluespec; -*-
//
// Variants of shared_skiplist_wm.qnt for put, values and pairs, each with
// one requirement removed or one read site made plain.  Each module says
// whether it is expected to fail; see spec/README.md for the results.

// ---------------------------------------------------------------------
// Every load plain.  Expected to FAIL `safety`.
// ---------------------------------------------------------------------


module wsl_put_remove_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }],
               [{ op: "remove", key: 1, h: 0 }, { op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_remove_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }],
               [{ op: "remove", key: 1, h: 0 }, { op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_put_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }], [{ op: "put", key: 1, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_put_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "put", key: 1, h: 1 }], [{ op: "put", key: 1, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_value_reuse_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "get", key: 1, h: 0 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_value_reuse_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "get", key: 1, h: 0 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_reused_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_reused_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_dead_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_dead_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_dead_p_help {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }],
               [{ op: "add", key: 1, h: 1 }, { op: "put", key: 1, h: 1 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1], PLAIN = Set("help"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_pair_reuse_p_pkey {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 13, h: 1 }],
               [{ op: "put", key: 11, h: 1 }, { op: "put", key: 14, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 14], PLAIN = Set("pkey"), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 5, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_pair_dead_p_pkey {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 11, h: 0 }], [{ op: "put", key: 13, h: 1 }],
               [{ op: "get", key: 12, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [11, 12, 13], PLAIN = Set("pkey"), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 4, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_put_reused_pairs_p_pkey {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "put", key: 1, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("pkey"), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

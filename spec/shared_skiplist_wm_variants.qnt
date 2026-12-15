// -*- mode: Bluespec; -*-
//
// Variants of shared_skiplist_wm.qnt, each with one requirement removed or
// one read site made plain.  Each module says whether it is expected to
// fail; see spec/README.md for the results.

// ---------------------------------------------------------------------
// Every load plain.  Expected to FAIL `safety`.
// ---------------------------------------------------------------------


module wsl_recycle_get_plain {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1],
    PLAIN = Set("link", "node", "valid", "own"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_recycle_get_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_recycle_get_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_recycle_get_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_recycle_get_p_own {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("own"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_reuse_pred_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_reuse_pred_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_reuse_pred_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_reuse_pred_p_own {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set("own"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove_p_own {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set("own"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_recycle_get_pairs_p_pkey {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set("pkey"), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_reuse_pred_pairs_p_pkey {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 3, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 1], INIT = [1, 3], PLAIN = Set("pkey"), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove_nofence {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set(), KMAX = 6, FENCES = Set(), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove_ins_only {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set(), KMAX = 6, FENCES = Set("ins"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_add_remove_rem_only {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 2, h: 2 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 2, HEIGHTS = [2, 2], INIT = [3], PLAIN = Set(), KMAX = 6, FENCES = Set("rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

module wsl_recycle_get_lo_first {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }, { op: "add", key: 2, h: 1 }],
               [{ op: "get", key: 1, h: 0 }, { op: "get", key: 2, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1], PLAIN = Set(), KMAX = 6, FENCES = Set("ins", "rem"),
    BLOCKS = 2, STORE_HI_FIRST = false, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

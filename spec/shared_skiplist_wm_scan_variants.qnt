// -*- mode: Bluespec; -*-
//
// Scan variants of shared_skiplist_wm_evict.qnt: each configuration with one
// read site plain.  A variant fails where that load must be ordered; the
// README records which.  Kept apart from the configurations to stay under
// Quint's translation limit (about 20 to 40 instances in one file, fewer as the model grows).


// wsl_scan_reuse with "link" loads plain
module wsl_scan_reuse_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse with "node" loads plain
module wsl_scan_reuse_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse with "valid" loads plain
module wsl_scan_reuse_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse with "vword" loads plain
module wsl_scan_reuse_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse with "copy" loads plain
module wsl_scan_reuse_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_put with "link" loads plain
module wsl_scan_put_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_put with "node" loads plain
module wsl_scan_put_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_put with "valid" loads plain
module wsl_scan_put_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_put with "vword" loads plain
module wsl_scan_put_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_put with "copy" loads plain
module wsl_scan_put_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "put", key: 1, h: 1 }, { op: "put", key: 2, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 1, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse_pairs with "link" loads plain
module wsl_scan_reuse_pairs_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse_pairs with "node" loads plain
module wsl_scan_reuse_pairs_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse_pairs with "valid" loads plain
module wsl_scan_reuse_pairs_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse_pairs with "vword" loads plain
module wsl_scan_reuse_pairs_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse_pairs with "copy" loads plain
module wsl_scan_reuse_pairs_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_scan_reuse_pairs with "pkey" loads plain
module wsl_scan_reuse_pairs_p_pkey {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "scan", key: 0, h: 9 }],
               [{ op: "remove", key: 2, h: 0 }, { op: "add", key: 4, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1, 1], INIT = [1, 2, 3], PLAIN = Set("pkey"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 3, STORE_HI_FIRST = true, PDIV = 10, EVICT = "none", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

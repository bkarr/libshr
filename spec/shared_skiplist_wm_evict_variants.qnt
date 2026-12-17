// -*- mode: Bluespec; -*-
//
// Eviction variants of shared_skiplist_wm_evict.qnt: each configuration with one
// read site plain.  A variant fails where that load must be ordered; the
// README records which.  Kept apart from the configurations to stay under
// Quint's translation limit (about 20 to 40 instances in one file, fewer as the model grows).


// wsl_evict_low with "link" loads plain
module wsl_evict_low_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_low with "node" loads plain
module wsl_evict_low_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_low with "valid" loads plain
module wsl_evict_low_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_low with "vword" loads plain
module wsl_evict_low_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_low with "copy" loads plain
module wsl_evict_low_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "get", key: 1, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_high with "link" loads plain
module wsl_evict_high_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2, 3], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "high", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_high with "node" loads plain
module wsl_evict_high_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2, 3], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "high", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_high with "valid" loads plain
module wsl_evict_high_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2, 3], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "high", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_high with "vword" loads plain
module wsl_evict_high_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2, 3], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "high", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_high with "copy" loads plain
module wsl_evict_high_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 1, h: 1 }],
               [{ op: "get", key: 3, h: 0 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [2, 3], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "high", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_scan with "link" loads plain
module wsl_evict_scan_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "scan", key: 0, h: 9 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_scan with "node" loads plain
module wsl_evict_scan_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "scan", key: 0, h: 9 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_scan with "valid" loads plain
module wsl_evict_scan_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "scan", key: 0, h: 9 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_scan with "vword" loads plain
module wsl_evict_scan_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "scan", key: 0, h: 9 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_scan with "copy" loads plain
module wsl_evict_scan_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "add", key: 3, h: 1 }],
               [{ op: "scan", key: 0, h: 9 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_dead with "link" loads plain
module wsl_evict_dead_p_link {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("link"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_dead with "node" loads plain
module wsl_evict_dead_p_node {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("node"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_dead with "valid" loads plain
module wsl_evict_dead_p_valid {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("valid"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_dead with "vword" loads plain
module wsl_evict_dead_p_vword {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("vword"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_dead with "copy" loads plain
module wsl_evict_dead_p_copy {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("copy"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

// wsl_evict_dead with "help" loads plain
module wsl_evict_dead_p_help {
  import shared_skiplist_wm(
    SCRIPTS = [[{ op: "remove", key: 1, h: 0 }], [{ op: "add", key: 3, h: 1 }]],
    MAXH = 1, HEIGHTS = [1, 1], INIT = [1, 2], PLAIN = Set("help"), KMAX = 6, FENCES = Set("ins", "rem"), BLOCKS = 2, STORE_HI_FIRST = true, PDIV = 1, EVICT = "low", CRASHABLE = Set(), POOLS = "ghost", POOL_GEN = true, ALIAS = "none").* from "./shared_skiplist_wm"
}

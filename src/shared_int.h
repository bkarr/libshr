#ifndef SHAREDINT_H_
#define SHAREDINT_H_

#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <shared.h>


/*============================================================================
    Architecture Validation
============================================================================*/
#if !defined(__x86_64__) && !defined(__aarch64__) && !defined(__i386__)
    #warning "Untested architecture: only x86_64, i386, and aarch64 are validated"
#endif

/*============================================================================
    Type Definitions
============================================================================*/

/* Unified type - __atomic_* builtins work directly on volatile long */
typedef volatile long atomictype;

/* Both x86_64 and aarch64 are 64-bit architectures with 8-byte longs */
#if defined(__x86_64__) || defined(__aarch64__)
#define SZ_SHIFT 3
#define REM 7
#else
/* 32-bit fallback (i386) */
#define SZ_SHIFT 2
#define REM 3
#endif

#define LONG_BIT (CHAR_BIT * sizeof(long))

// define unchanging file system related constants
// the owner only: objects are always opened for reading and writing, so more
// than that let others read the data but not use the object
#define FILE_MODE (S_IRUSR | S_IWUSR)
#define SHR_OBJ_DIR "/dev/shm/"
#define HIDDEN_PREFIX ".shr_new_"   // name of an object still being created


// musl's <limits.h> defines PAGE_SIZE as a macro, which would replace the
// name of the constant below
#undef PAGE_SIZE

// define useful integer constants (mostly sizes and offsets)
enum shr_constants
{

    PAGE_SHIFT = 12,        // number of shifts to equal a page
    GROWTH_SHIFT = 3,       // expand grows the object by at least 1/8 of its size
    PAGE_SIZE = 4096,       // initial size of memory mapped file and expansion multiple
    MEM_SLOTS = 48,         // number of memory bucket allocation slots

};



// define shared data structure base offsets
enum shr_base_disp
{

    OBJ = 0,                                        // memory object identifier
    VERSION,                                        // implementation version number
    SIZE,                                           // size of mmapped array in slots
    EXPAND_SIZE,                                    // size for current expansion
    FREE_HEAD,                                      // free node list head
    FREE_HD_CNT,                                    // free node head counter
    DATA_ALLOC,                                     // next available data allocation slot
    COUNT,                                          // number of items in structure
    BUFFER,                                         // max buffer size needed to read
    FLAGS,                                          // configuration flag values
    ID_CNTR,                                        // unique id/generation counter
    MAX_SIZE,                                       // maximum size of mapped memory allowed in slots
    FREE_TAIL,                                      // free node list tail
    FREE_TL_CNT,                                    // free node tail counter
    MEM_BKT_START,                                  // start of free memory bucket slots
    MEM_BKT_END = (MEM_BKT_START + (MEM_SLOTS * 2)),    // allocate space for free memory bucket slots
    BASE = MEM_BKT_END

};


typedef unsigned long ulong;

/*
 * DWORD: 128-bit double-word for atomic operations
 *
 * Alignment requirements:
 * - x86_64: CMPXCHG16B requires 16-byte alignment
 * - ARM64: CASP (LSE) requires 16-byte alignment
 *
 * The __int128 member enables unified atomic operations via __atomic_* builtins
 */
typedef union {
    struct {
        atomictype low;
        atomictype high;
    };
    __int128 full;  /* For unified 128-bit atomic access */
} __attribute__((aligned(16))) DWORD;


/*
    reference to critbit trie node
*/
typedef struct idx_ref idx_ref_s;


/*
    internal node of critbit trie index
*/
typedef struct idx_node idx_node_s;


/*
    leaf node of critbit trie index
*/
typedef struct idx_leaf idx_leaf_s;


/*
    structure for managing mmapped data
*/
typedef struct extent
{

    struct extent *next;
    long *array;
    long size;
    long slots;

} extent_s;

/*
    view structure
*/
typedef struct view
{

    sh_status_e status;
    long slot;
    extent_s *extent;

} view_s;


#define BASEFIELDS          \
    char *name;             \
    extent_s *prev;         \
    extent_s *current;      \
    atomictype accessors;   \
    atomictype releasing;   \
    int fd;                 \
    int prot;               \
    int flags


/*
    base structure
*/
typedef struct shr_base
{

    BASEFIELDS;

} shr_base_s;



/*============================================================================
    Unified Atomic Operations

    These use __atomic_* builtins which work on both x86_64 and ARM64.

    Memory Ordering:
    - __ATOMIC_ACQ_REL provides acquire-release semantics
    - On x86_64: Generates same instructions as __sync_* (LOCK prefix = full barrier)
    - On ARM64: Generates proper barrier instructions (CASPAL, LDADDAL with LSE)

    This unified approach:
    - Eliminates architecture-specific #ifdef blocks
    - Guarantees correctness on ARM's relaxed memory model
    - Has zero performance cost on x86_64 (identical generated code)
============================================================================*/

/*
 * Atomic Fetch-Add
 * x86_64: Generates LOCK XADD
 * ARM64:  Generates LDADDAL (LSE) or LDAXR/STLXR loop
 */
#define AFA(mem, v) __atomic_fetch_add(mem, v, __ATOMIC_ACQ_REL)

/*
 * Atomic Fetch-Sub
 * x86_64: Generates LOCK XADD (with negated value)
 * ARM64:  Generates LDADDAL (LSE) with negated value
 */
#define AFS(mem, v) __atomic_fetch_sub(mem, v, __ATOMIC_ACQ_REL)

/*
 * Compare-And-Swap (64-bit)
 * x86_64: Generates LOCK CMPXCHG
 * ARM64:  Generates CASAL (LSE) or LDAXR/STLXR loop
 *
 * Returns: 1 on success, 0 on failure
 * On failure, *old is updated with the current value
 */
static inline char CAS(
    atomictype *mem,
    long *old,
    long new
) {
    return __atomic_compare_exchange_n(
        mem,
        old,
        new,
        0,                  /* strong: don't allow spurious failures */
        __ATOMIC_ACQ_REL,   /* success memory order: acquire-release */
        __ATOMIC_ACQUIRE    /* failure memory order: acquire */
    );
}

/*
 * Double-Word Compare-And-Swap (128-bit)
 * Both use the __sync builtin. GCC 7 and later never inline a 16 byte
 * __atomic compare and exchange: they call libatomic, which may take a lock
 * private to the process. It does on x86_64 musl, and on ARM64 in GCC 12 and
 * earlier (Ubuntu 22.04, Debian 12, the static one of Amazon Linux 2023) and,
 * without LSE2, in GCC 13. That is neither lock-free nor atomic between
 * processes: updates are lost, and shrq_killtest hangs. So nothing here links
 * with libatomic: a call to it should fail to link.
 *
 * x86_64: inline LOCK CMPXCHG16B (requires -mcx16)
 * ARM64:  inline CASPAL with LSE, else an inline LDXP/STLXP loop; with
 *         -moutline-atomics a call to libgcc's __aarch64_cas16_sync, which
 *         picks between them at run time
 *
 * Note: The DWORD union must be 16-byte aligned for both architectures.
 *
 * Returns: 1 on success, 0 on failure
 * On failure, *old is updated with the current value
 */
static inline char DWCAS(
    volatile DWORD *mem,
    DWORD *old,
    DWORD new
) {
#if defined(__x86_64__) || defined(__aarch64__)
    /* A full barrier, stronger than the acquire-release used elsewhere. */
    __int128 expected = old->full;
    __int128 seen = __sync_val_compare_and_swap( &mem->full, expected,
        new.full );
    if ( seen == expected ) {
        return 1;
    }
    old->full = seen;
    return 0;
#else
    return __atomic_compare_exchange_n(
        &mem->full,
        &old->full,
        new.full,
        0,                  /* strong */
        __ATOMIC_ACQ_REL,   /* success memory order */
        __ATOMIC_ACQUIRE    /* failure memory order */
    );
#endif
}

/*============================================================================
    Spin-Wait Pause Hint

    Signals to the CPU that this is a spin-wait loop, reducing power
    consumption and improving performance by avoiding memory order violations.
============================================================================*/
#if defined(__x86_64__) || defined(__i386__)
    #define SPIN_PAUSE() __builtin_ia32_pause()
#elif defined(__aarch64__)
    #define SPIN_PAUSE() __asm__ __volatile__("yield" ::: "memory")
#else
    #define SPIN_PAUSE() ((void)0)
#endif


/*============================================================================
    Ordered Reads

    ORDER_READS() makes every later load at least as new as anything this
    thread has already read. It is needed where a decision compares two
    separately loaded words, such as HEAD and TAIL.

    x86_64: loads already execute in program order (TSO), so only a compiler
            barrier is needed to stop loads being merged or moved across it.
    other:  independent loads may be satisfied out of order (ARM), so a full
            fence is issued (DMB ISH on ARM64).
============================================================================*/
/*
 * ALOAD is an ordered load of one word: it returns the word and makes every
 * later load at least as new as what it returned.
 * x86_64: an ordinary MOV
 * ARM64:  LDAR
 */
#define ALOAD(mem) __atomic_load_n( (atomictype*) (mem), __ATOMIC_ACQUIRE )

#if defined(__x86_64__) || defined(__i386__)
    #define ORDER_READS() __asm__ __volatile__("" ::: "memory")
#else
    #define ORDER_READS() __atomic_thread_fence(__ATOMIC_SEQ_CST)
#endif

/*
 * ASTORE is a release store of one word: a thread that reads it with an
 * ordered load sees every store this thread made before it.  A run of them
 * becomes visible in program order.
 * x86_64: an ordinary MOV
 * ARM64:  STLR
 */
#define ASTORE(mem, v) __atomic_store_n( (atomictype*) (mem), (v), __ATOMIC_RELEASE )

/*
 * FULL_FENCE orders every earlier load and store before every later one,
 * including a store before a later load, which acquire and release do not.
 * x86_64: MFENCE
 * ARM64:  DMB ISH
 */
#define FULL_FENCE() __atomic_thread_fence( __ATOMIC_SEQ_CST )


extern sh_status_e convert_to_status(
    int err                 // errno value
);

extern sh_status_e validate_name(
    char const * const name
);


extern sh_status_e validate_existence(
    char const * const name,        // name string of shared memory file
    size_t *size                    // pointer to size field -- possibly NULL
);

extern sh_status_e create_base_object(
    shr_base_s **base,      // address of base struct pointer -- not NULL
    size_t size,            // size of structure to allocate
    char const * const name,// name of q as a null terminated string -- not NULL
    char const * const tag, // tag to initialize base shared memory structure
    int tag_len,            // length of tag
    long version            // version for memory layout
);

extern sh_status_e create_hidden_object(
    shr_base_s **base,      // address of base struct pointer -- not NULL
    size_t size,            // size of structure to allocate
    char const * const name,// name it is to have -- not NULL
    long version            // version for memory layout
);

extern sh_status_e publish_object(
    shr_base_s *base,       // object from create_hidden_object -- not NULL
    char const * const name,// name to give it -- not NULL
    char const * const tag, // tag to initialize base shared memory structure
    int tag_len             // length of tag
);

extern void discard_object(
    shr_base_s **base       // address of base struct pointer -- not NULL
);

extern void prime_list(

    shr_base_s *base,           // pointer to base struct -- not NULL
    long slot_count,            // size of item in array slots
    long head,                  // queue head slot number
    long head_counter,          // queue head gen counter
    long tail,                  // queue tail slot number
    long tail_counter           // queue tail gen counter

);

extern void init_data_allocator(
    shr_base_s *base,   // pointer to base struct -- not NULL
    long start          // start location for data allocations
);


extern bool set_flag(
    long *array,
    long indicator
);


extern bool clear_flag(
    long *array,
    long indicator
);


extern void update_buffer_size(
    long *array,
    long space,
    long vcnt
);


extern view_s resize_extent(
    shr_base_s *base,   // pointer to base struct -- not NULL
    extent_s *extent    // pointer to working extent -- not NULL
);


extern view_s expand(
    shr_base_s *base,   // pointer to base struct -- not NULL
    extent_s *extent,   // pointer to current extent -- not NULL
    long slots          // number of slots to allocate
);


extern view_s insure_in_range(
    shr_base_s *base,   // pointer to base struct -- not NULL
    long start          // starting slot
);


extern void add_end(
    shr_base_s *base,   // pointer to base struct -- not NULL
    long slot,          // slot reference
    long tail           // tail slot of list
);


extern long remove_front(
    shr_base_s *base,   // pointer to base struct -- not NULL
    long ref,           // expected slot number -- 0 if no interest
    long gen,           // generation count
    long head,          // head slot of list
    long tail           // tail slot of list
);


extern view_s alloc_idx_slots(
    shr_base_s *base    // pointer to base struct -- not NULL
);


extern view_s alloc_new_data(
    shr_base_s *base,    // pointer to base struct -- not NULL
    long slots
);


extern sh_status_e free_data_slots(
    shr_base_s *base,   // pointer to base struct -- not NULL
    long slot           // start of slot range
);


extern view_s reuse_data_slots(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slot,          // block owned by caller
    long slots          // number of slots needed

);


extern view_s alloc_exact_data(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slots          // number of slots to allocate

);


extern view_s alloc_data_slots(
    shr_base_s *base,   // pointer to base struct -- not NULL
    long slots          // number of slots to allocate
);

extern view_s realloc_pooled_mem(
    shr_base_s *base,           // pointer to base struct -- not NULL
    long slot_count,            // size as number of slots
    long head,                  // list head slot
    long head_counter,          // list head counter slot
    long tail                   // list tail slot
);

extern void release_prev_extents(
    shr_base_s *base    // pointer to base struct -- not NULL
);


/*
    key_apart_from_buffer -- makes a private copy of a key that lies in the
    buffer that the call is to write to

    A caller may pass on a key that the call before left in the buffer. Once the
    buffer has been written to, or replaced, the key is no longer there, and a
    call that has to look again would look for something else.

    effects:

    *key is the key to use, and *copy is for the caller to free; it is NULL if
    the key was apart already, and then no memory is needed

    returns SH_OK, or SH_ERR_NOMEM if there is no memory for the copy
*/
static inline sh_status_e key_apart_from_buffer(

    uint8_t **key,          // address of pointer to key -- not NULL
    size_t klength,         // length of key
    void *buffer,           // buffer, or NULL
    size_t buff_size,       // size of buffer
    uint8_t **copy          // address of pointer to copy -- not NULL

)   {

    uintptr_t k = (uintptr_t) *key;
    uintptr_t b = (uintptr_t) buffer;
    *copy = NULL;

    if ( klength == 0 || buffer == NULL ||
         ( k < b ? b - k >= klength : k - b >= buff_size ) ) {

        return SH_OK;
    }

    *copy = (uint8_t*) malloc( klength );
    if ( *copy == NULL ) {

        return SH_ERR_NOMEM;
    }

    memcpy( *copy, *key, klength );
    *key = *copy;
    return SH_OK;
}


extern sh_status_e perform_name_validations(
    char const * const name,        // name string of shared memory file
    size_t *size                    // pointer to size field -- possibly NULL
);

extern sh_status_e release_mapped_memory(
    shr_base_s **base       // address of base struct pointer-- not NULL
);

extern sh_status_e map_shared_memory(
    shr_base_s **base,          // address of base struct pointer-- not NULL
    char const * const name,    // name as null terminated string -- not NULL
    size_t size                 // size of shared memory
);


extern void close_base(
    shr_base_s *base    // pointer to base struct -- not NULL
);

#endif // SHAREDINT_H_

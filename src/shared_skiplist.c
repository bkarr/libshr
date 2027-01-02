/*
The MIT License (MIT)

Copyright (c) 2026 Bryan Karr

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

*/


#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <shared_skiplist.h>
#include "shared_int.h"


#define SHSL "shsl"

#define LINK_MARK   1L      // low word of a link: the node is being removed at this level
#define VW_DEAD     1L      // low word of a value word: the key has been removed


// define useful integer constants (mostly sizes and offsets)
enum shr_sl_constants
{

    SLVERSION = 1,          // skiplist memory layout version
    MAXH = 16,              // tallest tower, the head's height
    EVICT_TRIES = 8,        // evictions attempted for one add or put

};


/*
    A node is a tower of links, allocated once and never returned to the
    data allocator.  A freed node goes onto the free list for its height and
    is only ever reused as a node of that height, so a word read from a node
    that has been freed is always a word of some incarnation of a node.

    Every double word (value word, links) starts at an even slot, so it is
    16 byte aligned for DWCAS: blocks from the allocator start at even slots.
*/
enum shr_sl_node
{

    N_FNX,                  // free list: next free node (allocator word)
    N_FCN,                  // free list: head counter when pushed (allocator word)
    N_TOKEN,                // token of this incarnation, from ID_CNTR
    N_HEIGHT,               // number of levels, fixed when first allocated
    N_COUNT,                // shares still held, inserter and remover (S6)
    N_PREFIX,               // first 8 bytes of the key, big-endian, zero padded
    N_VWORD,                // value word low: pair slot | VW_DEAD
    N_VTOKEN,               // value word high: token of the value
    N_LINKS,                // level l: successor | LINK_MARK, then stamp

};


// a pair is one block holding a key and its value, immutable once published
enum shr_sl_pair
{

    P_TOTAL_SLOTS,          // number of slots allocated to the pair
    P_VALUE_LENGTH,         // value length
    P_KEY_LENGTH,           // key length
    P_SPARE,                // spare
    P_DATA_HDR,             // pair header length/start of key, then value

};


enum shr_sl_disp
{

    SL_HEAD = BASE,         // slot of the head tower
    SL_MODE,                // sl_full_e, set at create and never changed
    SL_POOLS,               // free node list of each height: top, counter
    HDR_END = SL_POOLS + ( 2 * MAXH ),  // end of skiplist header

};

_Static_assert( ( SL_POOLS & 1 ) == 0, "free list heads must be 16 byte aligned" );


/*
    skiplist structure
*/
struct shr_sl
{

    BASEFIELDS;
    long head;              // copy of SL_HEAD, which never changes
    sl_full_e mode;         // copy of SL_MODE, which never changes
    bool read_only;         // opened with SL_READ_ONLY: calls that change it fail

};


/*
    what a search looks for: a key, or a position before or after every key
*/
typedef struct target
{

    uint8_t *key;           // key, when bound is 0
    size_t klength;         // length of key
    uint64_t prefix;        // prefix of key
    int bound;              // -1 before every key, 1 after every key, 0 the key
    bool after;             // stop at the first key above key, not at key
    long tgt;               // S7: go on past other nodes of the key to this node

} target_s;


/*
    where a search stopped, at each level
*/
typedef struct path
{

    DWORD pws[ MAXH ];      // link of pred read and validated, at each level
    long preds[ MAXH ];     // last node before the target, at each level
    long succs[ MAXH ];     // first node at or after the target, at each level
    long fpn;               // pred at level 0
    long fpt;               // its token
    long fn;                // succ at level 0, or 0 at the end
    long ftok;              // its token
    int cmp;                // fn compared with the target: 0 is the key

} path_s;


/*==============================================================================

    private functions

    The protocol is the one checked in spec/shared_skiplist.qnt, and under
    ARM weak memory in spec/shared_skiplist_wm.qnt; spec/README.md describes
    both.  Rules, in short:

    S1  Every write of a link takes a new stamp from ID_CNTR, and every CAS
        and validation compares the whole double word.
    S2  A marked link is frozen: every CAS expects an unmarked word.  A node
        is unlinked by marking its levels top down, after it is dead (V1).
    S3  A search reads pred's link, curr's token, prefix (and key, K1) and
        link, then re-reads pred's link and pred's token, and restarts from
        the head on any difference, or when pred's link is marked.
    S4  A search unlinks every marked node it meets, by a DWCAS on pred's
        link from the word it validated.
    S5  An inserter links level 0, then each upper level, and after a full
        fence searches again if its node was marked meanwhile.
    S6  A node starts with a count of 2, inserter and remover; whoever takes
        it to 0 frees the node and its pair.
    S7  The final search of a remover, and of an inserter in S5, seeks the
        node, not the key.
    K1  A key is read from a pair between two reads of the value word that
        agree; nothing is decided on it before that.
    K2  A node's pair is freed with the node, not when the node dies.
    V1  The value word decides the value and the death of a key: a put
        replaces it, a remove sets VW_DEAD, each by one DWCAS.
    V2  After reading a node's value word, re-read its token.
    V3  A copy of a pair is used only if the value word is unchanged after.
    V4  An add or put that finds a dead node marks it itself and searches
        again.
    E1  The victim of an eviction, or a pop, is the live node at that end,
        removed as remove does.
    E2  The evicting thread keeps the node its release freed, and the pair.
    E3  A key that would itself be evicted first is refused.
    R1  A scan that must restart seeks a key above the last one returned.

    Every load of skiplist state is an ALOAD, a copy is bracketed by
    ORDER_READS(), and reusing a node is a run of release stores, each
    double word high word first.

==============================================================================*/


/*
    reach -- returns pointer to slot, mapped for at least count slots, or NULL
*/
static long *reach(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long slot,              // first slot
    long count              // number of slots

)   {

    if ( slot <= 0 || count <= 0 ) {

        return NULL;
    }

    view_s view = insure_in_range( (shr_base_s*)sl, slot + count - 1 );
    if ( view.status != SH_OK ) {

        return NULL;
    }

    return view.extent->array + slot;
}


// reach the words of node x up to and including link l
static inline long *reach_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long x,                 // node
    int l                   // highest level needed

)   {

    return reach( sl, x, N_LINKS + ( 2 * ( l + 1 ) ) );
}


static inline long *link_at(

    long *np,               // pointer to node
    int l                   // level

)   {

    return &np[ N_LINKS + ( 2 * l ) ];
}


// ordered read of a double word, low word first
static inline DWORD read_dword(

    long *p                 // pointer to double word -- 16 byte aligned

)   {

    DWORD d;
    d.low = ALOAD( &p[ 0 ] );
    d.high = ALOAD( &p[ 1 ] );
    return d;
}


static inline bool same_dword(

    DWORD a,
    DWORD b

)   {

    return a.low == b.low && a.high == b.high;
}


// S1: a stamp or token never used before
static inline long new_stamp(

    shr_sl_s *sl            // pointer to skiplist struct -- not NULL

)   {

    return AFA( &sl->current->array[ ID_CNTR ], 1 );
}


/*
    guard_sl_memory -- keeps this handle's extents mapped until unguarded

    Every read through sl->current needs it, even of one header word: when
    threads share a handle, another thread can grow the skiplist and, if it
    finds no other call on the handle, unmap the extent just read.
*/
static inline void guard_sl_memory(

    shr_sl_s *sl            // pointer to skiplist struct -- not NULL

)   {

    ( void ) AFA( &sl->accessors, 1 );
    ORDER_READS();      // see guard_q_memory in shared_q.c
}


static inline void unguard_sl_memory(

    shr_sl_s *sl            // pointer to skiplist struct -- not NULL

)   {

    release_prev_extents( (shr_base_s*) sl );
    ( void ) AFS( &sl->accessors, 1 );
}


static long calc_data_slots(

    long length

)   {

    // calculate number of slots needed for data
    long space = length >> SZ_SHIFT;

    // account for remainder
    if ( length & REM ) {

        space += 1;
    }

    return space;
}


static sh_status_e resize_buffer(

    void **buffer,      // address of buffer pointer
    size_t *buff_size,  // pointer to length of buffer
    size_t total        // required size

)   {

    if ( total < sizeof(long) ) {

        total = sizeof(long);
    }

    if ( *buffer && *buff_size < total ) {

        free( *buffer );
        *buffer = NULL;
        *buff_size = 0;
    }

    if ( *buffer == NULL ) {

        *buffer = malloc( total );
        *buff_size = total;

        if ( *buffer == NULL ) {

            *buff_size = 0;
            return SH_ERR_NOMEM;
        }
    }

    return SH_OK;
}


// the first 8 bytes of a key, big-endian and zero padded: prefixes order as keys do
static uint64_t key_prefix(

    uint8_t *key,
    size_t klength

)   {

    uint64_t prefix = 0;

    for ( size_t i = 0; i < sizeof(uint64_t); i++ ) {

        prefix <<= 8;
        if ( i < klength ) {

            prefix |= key[ i ];
        }
    }

    return prefix;
}


static void key_target(

    target_s *t,            // target to set
    uint8_t *key,           // key
    size_t klength          // length of key

)   {

    *t = (target_s) { .key = key, .klength = klength,
                      .prefix = key_prefix( key, klength ) };
}


// a height for a new node: level l + 1 with probability 1 / 4 ^ l
static int pick_height(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long seed               // varies by call

)   {

    uint64_t z = (uint64_t) ALOAD( &sl->current->array[ ID_CNTR ] ) ^ (uint64_t) seed;
    z += 0x9e3779b97f4a7c15ULL;
    z = ( z ^ ( z >> 30 ) ) * 0xbf58476d1ce4e5b9ULL;
    z = ( z ^ ( z >> 27 ) ) * 0x94d049bb133111ebULL;
    z ^= z >> 31;

    int h = 1 + ( __builtin_ctzll( z | ( 1ULL << 62 ) ) >> 1 );
    return h > MAXH ? MAXH : h;
}


/*
    compare_pair_key -- compares the key of the pair a value word names (K1)

    The key is read between two reads of the value word that agree.  If they
    differ, a put replaced the pair: every pair of one node holds the same
    key, so it reads again.

    returns 0 with *cmp < 0, 0 or > 0 as the pair's key is below, equal to or
    above key; -1 if the value word does not name a pair (the node is being
    reused), and the search must restart
*/
static int compare_pair_key(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long *vp,               // pointer to value word
    uint8_t *key,           // key
    size_t klength,         // length of key
    int *cmp                // result

)   {

    while ( true ) {

        DWORD vw = read_dword( vp );
        long *pp = reach( sl, vw.low & ~VW_DEAD, P_DATA_HDR );
        if ( pp == NULL ) {

            return -1;
        }

        long total = ALOAD( &pp[ P_TOTAL_SLOTS ] );
        long klen = ALOAD( &pp[ P_KEY_LENGTH ] );

        if ( !same_dword( read_dword( vp ), vw ) ) {

            continue;
        }

        // the length is genuine unless the node is being reused
        if ( klen <= 0 || total < P_DATA_HDR + calc_data_slots( klen ) ) {

            return -1;
        }

        pp = reach( sl, vw.low & ~VW_DEAD, total );
        if ( pp == NULL ) {

            return -1;
        }

        size_t n = (size_t) klen < klength ? (size_t) klen : klength;

        ORDER_READS();
        int diff = memcmp( &pp[ P_DATA_HDR ], key, n );
        ORDER_READS();

        if ( !same_dword( read_dword( vp ), vw ) ) {

            continue;
        }

        if ( diff == 0 ) {

            diff = ( (size_t) klen > klength ) - ( (size_t) klen < klength );
        }

        *cmp = ( diff > 0 ) - ( diff < 0 );
        return 0;
    }
}


/*
    compare_node -- compares the key of node cp with the target

    The prefixes decide unless they are equal; then the key in the pair does
    (K1).  The caller acts on the result only after S3's re-reads.

    returns 0, or -1 if the search must restart
*/
static int compare_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long *cp,               // pointer to node
    target_s *t,            // what the search looks for
    int *cmp                // result

)   {

    if ( t->bound != 0 ) {

        *cmp = -t->bound;
        return 0;
    }

    uint64_t prefix = (uint64_t) ALOAD( &cp[ N_PREFIX ] );
    if ( prefix != t->prefix ) {

        *cmp = prefix < t->prefix ? -1 : 1;
        return 0;
    }

    return compare_pair_key( sl, &cp[ N_VWORD ], t->key, t->klength, cmp );
}


/*
    walk -- searches from pred down to level 0 (S3, S4, S7)

    returns true when the path is complete, false if the search must restart
    from the head
*/
static bool walk(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    target_s *t,            // what the search looks for
    path_s *path,           // where it stopped
    long pred,              // node to start from
    long ptok,              // its token, as read before
    int top                 // level to start at

)   {

    for ( int l = top; l >= 0; l-- ) {

        long *pp = reach_node( sl, pred, l );
        if ( pp == NULL ) {

            return false;
        }

        DWORD w = read_dword( link_at( pp, l ) );
        if ( w.low & LINK_MARK ) {

            return false;       // pred is being removed (S4)
        }

        long curr = w.low;

        while ( true ) {

            long *cp = NULL;
            long ct = 0;
            int cmp = 1;
            DWORD cw = { .low = 0, .high = 0 };

            if ( curr != 0 ) {

                cp = reach_node( sl, curr, l );
                if ( cp == NULL ) {

                    return false;
                }

                ct = ALOAD( &cp[ N_TOKEN ] );
                if ( compare_node( sl, cp, t, &cmp ) < 0 ) {

                    return false;
                }

                cw = read_dword( link_at( cp, l ) );
            }

            // S3: pred unchanged, so curr stayed linked and all read from it is one incarnation
            if ( !same_dword( read_dword( link_at( pp, l ) ), w ) ||
                 ALOAD( &pp[ N_TOKEN ] ) != ptok ) {

                return false;
            }

            if ( curr != 0 && ( cw.low & LINK_MARK ) ) {

                // S4: curr is being removed, unlink it at this level
                DWORD want = { .low = w.low & ~LINK_MARK, .high = w.high };
                DWORD next = { .low = cw.low & ~LINK_MARK, .high = new_stamp( sl ) };
                if ( !DWCAS( (DWORD*) link_at( pp, l ), &want, next ) ) {

                    return false;
                }

                w = next;
                curr = next.low;
                continue;
            }

            if ( curr != 0 &&
                 ( cmp < 0 ||
                   ( cmp == 0 && t->after ) ||
                   ( cmp == 0 && t->tgt != 0 && curr != t->tgt ) ) ) {

                pred = curr;
                ptok = ct;
                pp = cp;
                w = cw;
                curr = cw.low;
                continue;
            }

            path->preds[ l ] = pred;
            path->pws[ l ] = w;
            path->succs[ l ] = curr;

            if ( l == 0 ) {

                path->fpn = pred;
                path->fpt = ptok;
                path->fn = curr;
                path->ftok = ct;
                path->cmp = cmp;
            }

            break;
        }
    }

    return true;
}


/*
    find -- searches for the target from the head, restarting until it
    completes

    With start set, it first continues along level 0 from that node, which
    the caller found with token stok (a scan passing a dead node); a restart
    is from the head, for the same target (R1).
*/
static void find(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    target_s *t,            // what the search looks for
    path_s *path,           // where it stopped
    long start,             // node to continue from, or 0
    long stok               // its token

)   {

    if ( start != 0 && walk( sl, t, path, start, stok, 0 ) ) {

        return;
    }

    while ( true ) {

        long *hp = reach_node( sl, sl->head, MAXH - 1 );
        if ( hp != NULL &&
             walk( sl, t, path, sl->head, ALOAD( &hp[ N_TOKEN ] ), MAXH - 1 ) ) {

            return;
        }

        SPIN_PAUSE();
    }
}


/*
    mark_levels -- marks every level of node x, top down (S2, V4)

    A remover holds a share of x, so x is not reused while it marks.  A
    helper does not: it stops if x has been reused (V2).
*/
static void mark_levels(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long x,                 // dead node
    long xtok               // its token

)   {

    long *np = reach( sl, x, N_LINKS );
    if ( np == NULL ) {

        return;
    }

    long h = ALOAD( &np[ N_HEIGHT ] );
    if ( h < 1 || h > MAXH || ( np = reach_node( sl, x, h - 1 ) ) == NULL ) {

        return;
    }

    for ( int l = h - 1; l >= 0; ) {

        DWORD w = read_dword( link_at( np, l ) );
        if ( ALOAD( &np[ N_TOKEN ] ) != xtok ) {

            return;
        }

        if ( w.low & LINK_MARK ) {

            l--;
            continue;
        }

        DWORD m = { .low = w.low | LINK_MARK, .high = new_stamp( sl ) };
        if ( DWCAS( (DWORD*) link_at( np, l ), &w, m ) ) {

            l--;
        }
    }
}


/*
    push_node -- puts a node on the free list for its height

    The allocator words are the first two, which no reader of a node uses.
*/
static void push_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long x,                 // node no longer reachable
    long *np                // pointer to it

)   {

    long h = ALOAD( &np[ N_HEIGHT ] );
    long *head = &sl->current->array[ SL_POOLS + ( 2 * ( h - 1 ) ) ];

    while ( true ) {

        DWORD before = read_dword( head );
        np[ N_FNX ] = before.low;
        np[ N_FCN ] = before.high;
        DWORD after = { .low = x, .high = before.high + 1 };

        if ( DWCAS( (DWORD*) head, &before, after ) ) {

            break;
        }

        SPIN_PAUSE();
    }
}


/*
    pop_node -- takes a node from the free list for height h

    Both words of the head are ordered loads, so the next read after them is
    at least as new as both (spec/shared_skiplist_wm_pool.qnt).

    returns node, or 0 if the list is empty
*/
static long pop_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    int h                   // height

)   {

    long *head = &sl->current->array[ SL_POOLS + ( 2 * ( h - 1 ) ) ];

    while ( true ) {

        DWORD before = read_dword( head );
        if ( before.low == 0 ) {

            return 0;
        }

        long *np = reach( sl, before.low, N_LINKS );
        if ( np == NULL ) {

            return 0;
        }

        DWORD after = { .low = ALOAD( &np[ N_FNX ] ), .high = before.high + 1 };
        if ( DWCAS( (DWORD*) head, &before, after ) ) {

            return before.low;
        }

        SPIN_PAUSE();
    }
}


/*
    free_node -- frees node x and its pair (S6, K2)
*/
static void free_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long x,                 // node no longer reachable
    long *np                // pointer to it

)   {

    long pair = ALOAD( &np[ N_VWORD ] ) & ~VW_DEAD;
    if ( pair != 0 && reach( sl, pair, P_DATA_HDR ) != NULL ) {

        ( void ) free_data_slots( (shr_base_s*) sl, pair );
    }

    push_node( sl, x, np );
}


/*
    init_node -- makes node x an incarnation for a pair

    A reader may still hold x from an old incarnation, so each word is a
    release store, in the order token, prefix, value word, count, links,
    and each double word high word first: a reader reads the low word first,
    so a new low word comes with its new high word (spec/shared_skiplist_wm.qnt).

    returns token of the new incarnation
*/
static long init_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long *np,               // pointer to node, mapped for all its levels
    uint64_t prefix,        // prefix of the pair's key
    long pair               // pair

)   {

    long token = new_stamp( sl );
    long h = ALOAD( &np[ N_HEIGHT ] );

    ASTORE( &np[ N_TOKEN ], token );
    ASTORE( &np[ N_PREFIX ], (long) prefix );
    ASTORE( &np[ N_VTOKEN ], token );
    ASTORE( &np[ N_VWORD ], pair );
    ASTORE( &np[ N_COUNT ], 2 );

    for ( int l = 0; l < h; l++ ) {

        ASTORE( &link_at( np, l )[ 1 ], token );
        ASTORE( &link_at( np, l )[ 0 ], 0 );
    }

    return token;
}


/*
    alloc_node -- a new node of height h from unused memory

    returns node, or 0
*/
static long alloc_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    int h                   // height

)   {

    view_s view = alloc_exact_data( (shr_base_s*) sl, N_LINKS + ( 2 * h ) );
    if ( view.slot == 0 ) {

        return 0;
    }

    long *np = view.extent->array + view.slot;
    ASTORE( &np[ N_HEIGHT ], h );
    return view.slot;
}


/*
    make_pair -- allocates and fills a pair for key and value

    returns pair, or 0 if no memory is available
*/
static long make_pair(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    uint8_t *key,           // key
    size_t klength,         // length of key
    void *value,            // value
    size_t vlength          // length of value

)   {

    long slots = P_DATA_HDR + calc_data_slots( klength ) + calc_data_slots( vlength );
    view_s view = alloc_exact_data( (shr_base_s*) sl, slots );
    if ( view.slot == 0 ) {

        return 0;
    }

    return view.slot;
}


static void fill_pair(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long pair,              // pair allocated for key and value
    uint8_t *key,           // key
    size_t klength,         // length of key
    void *value,            // value
    size_t vlength          // length of value

)   {

    long *pp = reach( sl, pair, P_DATA_HDR );
    pp = reach( sl, pair, pp[ P_TOTAL_SLOTS ] );
    pp[ P_VALUE_LENGTH ] = vlength;
    pp[ P_KEY_LENGTH ] = klength;
    memcpy( &pp[ P_DATA_HDR ], key, klength );
    memcpy( &pp[ P_DATA_HDR + calc_data_slots( klength ) ], value, vlength );
}


/*
    reuse_pair -- makes the pair block an eviction freed (E2) hold a new pair

    returns pair, or 0 if the block is too small; then the block is freed
*/
static long reuse_pair(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long block,             // block of the victim's pair, owned by caller
    uint8_t *key,           // key
    size_t klength,         // length of key
    void *value,            // value
    size_t vlength          // length of value

)   {

    long slots = P_DATA_HDR + calc_data_slots( klength ) + calc_data_slots( vlength );
    long *pp = reach( sl, block, P_DATA_HDR );
    if ( pp == NULL ) {

        return 0;
    }

    if ( pp[ P_TOTAL_SLOTS ] < slots ) {

        ( void ) free_data_slots( (shr_base_s*) sl, block );
        return 0;
    }

    view_s view = reuse_data_slots( (shr_base_s*) sl, block, slots );
    return view.slot;
}


/*
    fetch_pair -- copies the key and value of the pair value word vw names

    The copy is used only if the value word is still vw after it (V3).

    returns 0, with item->status set; or -1 if the value word changed
*/
static int fetch_pair(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long *vp,               // pointer to value word
    DWORD vw,               // value word read, naming the pair
    bool want_key,          // copy the key
    bool want_value,        // copy the value
    sl_item_s *item,        // item to fill
    void **buffer,          // address of buffer pointer
    size_t *buff_size       // pointer to size of buffer

)   {

    long pair = vw.low & ~VW_DEAD;
    long *pp = reach( sl, pair, P_DATA_HDR );
    if ( pp == NULL ) {

        return -1;
    }

    long total = ALOAD( &pp[ P_TOTAL_SLOTS ] );
    long vlen = ALOAD( &pp[ P_VALUE_LENGTH ] );
    long klen = ALOAD( &pp[ P_KEY_LENGTH ] );

    if ( !same_dword( read_dword( vp ), vw ) ) {

        return -1;
    }

    // header is genuine
    long koff = P_DATA_HDR;
    long voff = koff + calc_data_slots( klen );
    if ( klen <= 0 || vlen <= 0 || voff + calc_data_slots( vlen ) > total ) {

        return -1;
    }

    pp = reach( sl, pair, total );
    if ( pp == NULL ) {

        return -1;
    }

    size_t vspace = want_value ? (size_t) calc_data_slots( vlen ) << SZ_SHIFT : 0;
    size_t need = vspace + ( want_key ? klen : 0 );
    if ( resize_buffer( buffer, buff_size, need ) != SH_OK ) {

        item->status = SH_ERR_NOMEM;
        return 0;
    }

    ORDER_READS();
    if ( want_value ) {

        memcpy( *buffer, &pp[ voff ], vlen );
    }

    if ( want_key ) {

        memcpy( (uint8_t*) *buffer + vspace, &pp[ koff ], klen );
    }
    ORDER_READS();

    if ( !same_dword( read_dword( vp ), vw ) ) {

        return -1;
    }

    item->status = SH_OK;
    item->token = vw.high;
    item->buffer = *buffer;
    item->buf_size = *buff_size;
    item->vlength = vlen;
    item->value = want_value ? *buffer : NULL;
    item->key = want_key ? (uint8_t*) *buffer + vspace : NULL;
    item->klength = want_key ? klen : 0;
    return 0;
}


/*
    finish_remove -- unlinks node x, which this thread killed, and gives up
    the remover's share (S2, S5, S6, S7)

    t is a target for x's key.

    returns true if that was the last share: the caller frees or keeps x
*/
static bool finish_remove(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long x,                 // dead node, the remover's share held
    long *np,               // pointer to it
    target_s *t             // x's key

)   {

    mark_levels( sl, x, ALOAD( &np[ N_TOKEN ] ) );

    // the rem fence of S5: the marks before the cleanup's reads
    FULL_FENCE();

    path_s path;
    t->tgt = x;
    t->after = false;
    find( sl, t, &path, 0, 0 );

    return AFS( &np[ N_COUNT ], 1 ) == 1;
}


/*
    link_upper -- links the upper levels of a node already linked at level 0,
    then gives up the inserter's share (S5, S6)
*/
static void link_upper(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    target_s *t,            // the node's key
    path_s *path,           // path of the search that linked level 0
    long x,                 // node
    long *np,               // pointer to it
    long ntok               // its token

)   {

    long h = ALOAD( &np[ N_HEIGHT ] );

    for ( int ul = 1; ul < h; ) {

        // point its own link at the successor found, unless it is marked
        DWORD own = read_dword( link_at( np, ul ) );
        if ( own.low & LINK_MARK ) {

            break;              // being removed: stop
        }

        DWORD next = { .low = path->succs[ ul ], .high = new_stamp( sl ) };
        if ( !DWCAS( (DWORD*) link_at( np, ul ), &own, next ) ) {

            continue;           // marked meanwhile: read it again
        }

        long *pp = reach_node( sl, path->preds[ ul ], ul );
        DWORD want = { .low = path->pws[ ul ].low & ~LINK_MARK, .high = path->pws[ ul ].high };
        DWORD to = { .low = x, .high = new_stamp( sl ) };

        if ( pp != NULL && DWCAS( (DWORD*) link_at( pp, ul ), &want, to ) ) {

            ul++;
            continue;
        }

        // the pred changed: search again, and go on only if x is still there
        find( sl, t, path, 0, 0 );
        if ( path->fn != x || path->ftok != ntok ) {

            break;              // removed meanwhile
        }
    }

    // the ins fence of S5: the links before the mark check
    FULL_FENCE();

    if ( ALOAD( link_at( np, 0 ) ) & LINK_MARK ) {

        path_s cleanup;
        t->tgt = x;
        find( sl, t, &cleanup, 0, 0 );
        t->tgt = 0;
    }

    if ( AFS( &np[ N_COUNT ], 1 ) == 1 ) {

        free_node( sl, x, np );
    }
}


/*
    reach_pair -- returns pointer to a pair that cannot be freed meanwhile,
    mapped for all its slots, or NULL
*/
static long *reach_pair(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    long pair               // pair of a node of which the caller holds a share

)   {

    long *pp = reach( sl, pair, P_DATA_HDR );
    return ( pp == NULL ) ? NULL : reach( sl, pair, ALOAD( &pp[ P_TOTAL_SLOTS ] ) );
}


/*
    take_end -- removes the live node at one end (E1)

    For a pop, item gets its key and value.  For an eviction, admit is the
    key being stored (E3), and the node and pair block that the release
    freed are given to the caller in *kept and *block (E2), else 0.

    returns SH_OK, SH_ERR_EMPTY if there is no key, SH_ERR_LIMIT if admit is
    worse than the end key, or SH_ERR_NOMEM for the buffer
*/
static sh_status_e take_end(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    sl_end_e end,           // which end
    target_s *admit,        // key being stored, or NULL for a pop
    sl_item_s *item,        // item to fill, or NULL
    void **buffer,          // address of buffer pointer
    size_t *buff_size,      // pointer to size of buffer
    long *kept,             // node kept, or NULL to free it
    long *block             // pair block kept, or NULL to free it

)   {

    target_s t = { .bound = ( end == SL_LOW ) ? -1 : 1 };
    path_s path;
    long v;
    long *np;
    DWORD vw;

    while ( true ) {

        find( sl, &t, &path, 0, 0 );
        v = ( end == SL_LOW ) ? path.fn : path.fpn;
        long vt = ( end == SL_LOW ) ? path.ftok : path.fpt;
        if ( v == 0 || v == sl->head ) {

            return SH_ERR_EMPTY;
        }

        np = reach( sl, v, N_LINKS );
        if ( np == NULL ) {

            continue;
        }

        vw = read_dword( &np[ N_VWORD ] );
        if ( ALOAD( &np[ N_TOKEN ] ) != vt ) {

            continue;           // V2: reused
        }

        if ( vw.low & VW_DEAD ) {

            mark_levels( sl, v, vt );       // V4
            continue;
        }

        if ( admit != NULL ) {

            int cmp;
            if ( compare_pair_key( sl, &np[ N_VWORD ], admit->key, admit->klength, &cmp ) < 0 ) {

                continue;
            }

            // E3: the end key would outlast the new one
            if ( ( end == SL_LOW && cmp > 0 ) || ( end == SL_HIGH && cmp < 0 ) ) {

                return SH_ERR_LIMIT;
            }
        }

        // V1: the removal
        DWORD dead = { .low = vw.low | VW_DEAD, .high = vw.high };
        if ( DWCAS( (DWORD*) &np[ N_VWORD ], &vw, dead ) ) {

            vw = dead;
            break;
        }
    }

    ( void ) AFS( &sl->current->array[ COUNT ], 1 );

    // dead, and this thread holds the remover's share, so the pair stays and
    // the copies cannot fail validation
    sh_status_e status = SH_OK;
    if ( item != NULL ) {

        while ( fetch_pair( sl, &np[ N_VWORD ], vw, true, true, item, buffer, buff_size ) < 0 ) {

            continue;
        }

        status = item->status;
    }

    // The cleanup seeks the node by its key (S7).  The key is used where it
    // is: the remover's share keeps the pair until the cleanup has returned,
    // and nothing else would do, since only a search for that key passes
    // every link to the node.
    long pair = vw.low & ~VW_DEAD;
    long *pp;
    while ( ( pp = reach_pair( sl, pair ) ) == NULL ) {

        continue;
    }

    key_target( &t, (uint8_t*) &pp[ P_DATA_HDR ], pp[ P_KEY_LENGTH ] );
    bool last = finish_remove( sl, v, np, &t );

    if ( last && kept != NULL ) {

        if ( block != NULL ) {

            *block = pair;

        } else {

            ( void ) free_data_slots( (shr_base_s*) sl, pair );
        }

        *kept = v;

    } else if ( last ) {

        free_node( sl, v, np );
    }

    return status;
}


/*
    evict -- makes room by removing the key at the evicted end (E1 to E3)

    returns SH_OK, or the status of take_end
*/
static sh_status_e evict(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    target_s *t,            // key being stored
    long *kept,             // node kept, if the release freed it
    long *block             // pair block kept, if the release freed it

)   {

    sl_end_e end = ( sl->mode == SL_EVICT_HIGH ) ? SL_HIGH : SL_LOW;
    return take_end( sl, end, t, NULL, NULL, NULL, kept, block );
}


// can an add or put that is out of memory evict?
static inline bool can_evict(

    shr_sl_s *sl            // pointer to skiplist struct -- not NULL

)   {

    return sl->mode != SL_FAIL_WHEN_FULL && ALOAD( &sl->current->array[ MAX_SIZE ] ) != 0;
}


/*
    get_pair -- a pair for key and value, evicting if out of memory

    returns pair, or 0 with *status set
*/
static long get_pair(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    target_s *t,            // key
    void *value,            // value
    size_t vlength,         // length of value
    long *kept,             // node kept by an eviction
    sh_status_e *status     // status on failure

)   {

    for ( int tries = 0; ; tries++ ) {

        long pair = make_pair( sl, t->key, t->klength, value, vlength );
        if ( pair != 0 ) {

            return pair;
        }

        if ( !can_evict( sl ) || tries >= EVICT_TRIES ) {

            *status = SH_ERR_NOMEM;
            return 0;
        }

        long node = 0;
        long block = 0;
        *status = evict( sl, t, &node, &block );
        if ( *status == SH_ERR_EMPTY ) {

            *status = SH_ERR_NOMEM;
        }

        if ( node != 0 ) {

            if ( *kept != 0 ) {

                push_node( sl, *kept, reach_node( sl, *kept, 0 ) );
            }
            *kept = node;
        }

        if ( *status != SH_OK ) {

            return 0;
        }

        if ( block != 0 ) {

            pair = reuse_pair( sl, block, t->key, t->klength, value, vlength );
            if ( pair != 0 ) {

                return pair;
            }
        }
    }
}


/*
    get_node -- a node for a new key: one an eviction kept, one of height h,
    a new one, one of any height, or one an eviction frees (E2)

    returns node, or 0 with *status set
*/
static long get_node(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    target_s *t,            // key
    int h,                  // height wanted
    long *kept,             // node kept by an eviction
    sh_status_e *status     // status on failure

)   {

    for ( int tries = 0; ; tries++ ) {

        if ( *kept != 0 ) {

            long x = *kept;
            *kept = 0;
            return x;
        }

        long x = pop_node( sl, h );
        if ( x == 0 ) {

            x = alloc_node( sl, h );
        }

        // a tower's height only balances the list
        for ( int i = MAXH; x == 0 && i > 0; i-- ) {

            x = pop_node( sl, i );
        }

        if ( x != 0 ) {

            return x;
        }

        if ( !can_evict( sl ) || tries >= EVICT_TRIES ) {

            *status = SH_ERR_NOMEM;
            return 0;
        }

        *status = evict( sl, t, kept, NULL );
        if ( *status == SH_ERR_EMPTY ) {

            *status = SH_ERR_NOMEM;
        }

        if ( *status != SH_OK ) {

            return 0;
        }
    }
}


/*
    store_pair -- adds a key, or with old set puts it (S5, V1, V2, V4)

    A put copies the value it replaces into the buffer, as old, before its
    DWCAS: if the DWCAS succeeds that copy is the value replaced.  old->value
    is NULL if the key was inserted.
*/
static sh_status_e store_pair(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    uint8_t *key,           // key
    size_t klength,         // length of key
    void *value,            // value
    size_t vlength,         // length of value
    sl_item_s *old,         // put: the value replaced; add: NULL
    void **buffer,          // put: address of buffer pointer
    size_t *buff_size       // put: pointer to size of buffer

)   {

    sh_status_e status = SH_OK;
    target_s t;
    key_target( &t, key, klength );

    long kept = 0;
    long pair = get_pair( sl, &t, value, vlength, &kept, &status );
    if ( pair == 0 ) {

        if ( kept != 0 ) {

            push_node( sl, kept, reach_node( sl, kept, 0 ) );
        }
        return status;
    }

    fill_pair( sl, pair, key, klength, value, vlength );

    long x = 0;
    long *np = NULL;
    long ntok = 0;
    path_s path;

    find( sl, &t, &path, 0, 0 );

    while ( true ) {

        if ( path.fn != 0 && path.cmp == 0 ) {

            // the key is present
            long *fp = reach( sl, path.fn, N_LINKS );
            if ( fp == NULL ) {

                find( sl, &t, &path, 0, 0 );
                continue;
            }

            DWORD vw = read_dword( &fp[ N_VWORD ] );
            if ( ALOAD( &fp[ N_TOKEN ] ) != path.ftok ) {

                find( sl, &t, &path, 0, 0 );    // V2: reused
                continue;
            }

            if ( vw.low & VW_DEAD ) {

                mark_levels( sl, path.fn, path.ftok );  // V4
                find( sl, &t, &path, 0, 0 );
                continue;
            }

            if ( old == NULL ) {

                status = SH_ERR_CONFLICT;
                break;
            }

            if ( fetch_pair( sl, &fp[ N_VWORD ], vw, false, true, old, buffer, buff_size ) < 0 ) {

                find( sl, &t, &path, 0, 0 );    // V3: replaced meanwhile
                continue;
            }

            if ( old->status != SH_OK ) {

                status = old->status;
                break;
            }

            // V1: replace the value, and free the old pair at once
            DWORD nw = { .low = pair, .high = new_stamp( sl ) };
            if ( DWCAS( (DWORD*) &fp[ N_VWORD ], &vw, nw ) ) {

                if ( reach( sl, vw.low, P_DATA_HDR ) != NULL ) {

                    ( void ) free_data_slots( (shr_base_s*) sl, vw.low );
                }
                pair = 0;
                break;
            }

            find( sl, &t, &path, 0, 0 );
            continue;
        }

        // the key is absent: link a node
        if ( x == 0 ) {

            x = get_node( sl, &t, pick_height( sl, pair ), &kept, &status );
            if ( x == 0 ) {

                break;
            }

            np = reach( sl, x, N_LINKS );
            if ( np != NULL ) {

                np = reach_node( sl, x, ALOAD( &np[ N_HEIGHT ] ) - 1 );
            }

            if ( np == NULL ) {

                x = 0;          // cannot happen: a node is mapped when allocated
                status = SH_ERR_NOMEM;
                break;
            }

            ntok = init_node( sl, np, t.prefix, pair );
        }

        // the node is not yet reachable: point each level at its successor
        long h = ALOAD( &np[ N_HEIGHT ] );
        long stamp = new_stamp( sl );
        for ( int l = 0; l < h; l++ ) {

            ASTORE( &link_at( np, l )[ 1 ], stamp );
            ASTORE( &link_at( np, l )[ 0 ], path.succs[ l ] );
        }

        long *pp = reach_node( sl, path.preds[ 0 ], 0 );
        DWORD want = { .low = path.pws[ 0 ].low & ~LINK_MARK, .high = path.pws[ 0 ].high };
        DWORD to = { .low = x, .high = new_stamp( sl ) };

        if ( pp != NULL && DWCAS( (DWORD*) link_at( pp, 0 ), &want, to ) ) {

            // the insert
            ( void ) AFA( &sl->current->array[ COUNT ], 1 );
            if ( old != NULL ) {

                *old = (sl_item_s) { .status = SH_OK };     // nothing replaced
            }
            link_upper( sl, &t, &path, x, np, ntok );
            x = 0;
            pair = 0;
            break;
        }

        find( sl, &t, &path, 0, 0 );
    }

    // what was not published goes back
    if ( x != 0 ) {

        push_node( sl, x, np );
    }

    if ( kept != 0 ) {

        push_node( sl, kept, reach_node( sl, kept, 0 ) );
    }

    if ( pair != 0 ) {

        ( void ) free_data_slots( (shr_base_s*) sl, pair );
    }

    return status;
}


/*
    remove_key -- removes a key, copying its value (V1, V2, S6)
*/
static sl_item_s remove_key(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    uint8_t *key,           // key
    size_t klength,         // length of key
    void **buffer,          // address of buffer pointer
    size_t *buff_size       // pointer to size of buffer

)   {

    target_s t;
    key_target( &t, key, klength );
    path_s path;
    long *np;
    DWORD vw;

    while ( true ) {

        find( sl, &t, &path, 0, 0 );
        if ( path.fn == 0 || path.cmp != 0 ) {

            return (sl_item_s) { .status = SH_ERR_NO_MATCH };
        }

        np = reach( sl, path.fn, N_LINKS );
        if ( np == NULL ) {

            continue;
        }

        vw = read_dword( &np[ N_VWORD ] );
        if ( ALOAD( &np[ N_TOKEN ] ) != path.ftok ) {

            continue;           // V2: reused
        }

        if ( vw.low & VW_DEAD ) {

            return (sl_item_s) { .status = SH_ERR_NO_MATCH };
        }

        DWORD dead = { .low = vw.low | VW_DEAD, .high = vw.high };
        if ( DWCAS( (DWORD*) &np[ N_VWORD ], &vw, dead ) ) {

            vw = dead;
            break;
        }
    }

    ( void ) AFS( &sl->current->array[ COUNT ], 1 );

    // the pair is held by the remover's share, so the copy cannot change
    sl_item_s item = { .status = SH_OK };
    while ( fetch_pair( sl, &np[ N_VWORD ], vw, false, true, &item, buffer, buff_size ) < 0 ) {

        continue;
    }

    // The cleanup seeks the node by its key (S7). The caller's may have been in
    // the buffer just written to, so the key is used where it is, as in take_end
    long pair = vw.low & ~VW_DEAD;
    long *pp;
    while ( ( pp = reach_pair( sl, pair ) ) == NULL ) {

        continue;
    }

    key_target( &t, (uint8_t*) &pp[ P_DATA_HDR ], pp[ P_KEY_LENGTH ] );

    if ( finish_remove( sl, path.fn, np, &t ) ) {

        free_node( sl, path.fn, np );
    }

    return item;
}


/*
    get_key -- copies the value of a key (V2, V3)
*/
static sl_item_s get_key(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    uint8_t *key,           // key
    size_t klength,         // length of key
    void **buffer,          // address of buffer pointer
    size_t *buff_size       // pointer to size of buffer

)   {

    target_s t;
    key_target( &t, key, klength );
    path_s path;

    while ( true ) {

        find( sl, &t, &path, 0, 0 );
        if ( path.fn == 0 || path.cmp != 0 ) {

            return (sl_item_s) { .status = SH_ERR_NO_MATCH };
        }

        long *np = reach( sl, path.fn, N_LINKS );
        if ( np == NULL ) {

            continue;
        }

        DWORD vw = read_dword( &np[ N_VWORD ] );
        if ( ALOAD( &np[ N_TOKEN ] ) != path.ftok ) {

            continue;           // V2: reused
        }

        if ( vw.low & VW_DEAD ) {

            return (sl_item_s) { .status = SH_ERR_NO_MATCH };
        }

        sl_item_s item = { .status = SH_OK };
        if ( fetch_pair( sl, &np[ N_VWORD ], vw, false, true, &item, buffer, buff_size ) == 0 ) {

            return item;
        }
    }
}


/*
    next_key -- the first live key after (or at) a key (R1)
*/
static sl_item_s next_key(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    target_s *t,            // where to start
    bool keys_only,         // copy no value
    void **buffer,          // address of buffer pointer
    size_t *buff_size       // pointer to size of buffer

)   {

    path_s path;
    find( sl, t, &path, 0, 0 );

    while ( true ) {

        if ( path.fn == 0 ) {

            return (sl_item_s) { .status = SH_ERR_EMPTY };
        }

        long *np = reach( sl, path.fn, N_LINKS );
        if ( np == NULL ) {

            find( sl, t, &path, 0, 0 );
            continue;
        }

        DWORD vw = read_dword( &np[ N_VWORD ] );
        if ( ALOAD( &np[ N_TOKEN ] ) != path.ftok ) {

            find( sl, t, &path, 0, 0 );     // R1: from the head, same target
            continue;
        }

        if ( vw.low & VW_DEAD ) {

            // skip it: go on along level 0 from it
            find( sl, t, &path, path.fn, path.ftok );
            continue;
        }

        sl_item_s item = { .status = SH_OK };
        if ( fetch_pair( sl, &np[ N_VWORD ], vw, true, !keys_only, &item, buffer, buff_size ) == 0 ) {

            return item;
        }
    }
}


static sh_status_e format_as_skiplist(

    shr_sl_s *sl,           // pointer to skiplist struct -- not NULL
    size_t max_size,        // max memory limit
    sl_full_e when_full     // evict or fail at the limit

)   {

    init_data_allocator( (shr_base_s*)sl, HDR_END );
    long *array = sl->current->array;

    array[ MAX_SIZE ] = max_size;
    array[ SL_MODE ] = when_full;

    long head = alloc_node( sl, MAXH );
    if ( head < HDR_END ) {

        return SH_ERR_NOMEM;
    }

    long *hp = reach_node( sl, head, MAXH - 1 );
    ( void ) init_node( sl, hp, 0, 0 );
    hp[ N_COUNT ] = 1;          // never freed
    sl->current->array[ SL_HEAD ] = head;

    return SH_OK;
}


static sh_status_e initialize_skiplist_struct(

    shr_sl_s **sl           // address of skiplist struct pointer -- not NULL

) {

    *sl = calloc( 1, sizeof(shr_sl_s) );
    if ( *sl == NULL ) {

        return SH_ERR_NOMEM;
    }

    (*sl)->current = calloc( 1, sizeof(extent_s) );
    if ( (*sl)->current == NULL ) {

        free( *sl );
        *sl = NULL;
        return SH_ERR_NOMEM;
    }

    (*sl)->prev = (*sl)->current;

    return SH_OK;
}


static bool is_valid_skiplist(

    shr_sl_s *sl            // pointer to skiplist

)   {

    if ( memcmp( &sl->current->array[ OBJ ], SHSL, sizeof(SHSL) - 1 ) != 0 ) {

        return false;
    }

    if ( sl->current->array[ VERSION ] != SLVERSION ) {

        return false;
    }

    return true;
}


static bool valid_buffer(

    void **buffer,          // address of buffer pointer
    size_t *buff_size       // pointer to size of buffer

)   {

    return buffer != NULL && buff_size != NULL && ( *buffer == NULL || *buff_size != 0 );
}


/*==============================================================================

    public function interface

==============================================================================*/


/*
    shr_sl_create -- create shared memory skiplist using name

    Creates a skiplist of key/value pairs ordered by key, in shared memory
    named name.  max_size limits the memory it may use, in bytes, a multiple
    of 4096, or 0 for no limit.  At the limit an add or put that needs memory
    evicts the smallest key (SL_EVICT_LOW) or the largest (SL_EVICT_HIGH), or
    fails with SH_ERR_NOMEM (SL_FAIL_WHEN_FULL).  A skiplist without a limit
    fails only when the system has no memory.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if pointer to skiplist struct or name is NULL, max_size is
                    not 0 or a multiple of 4096, or when_full is not valid
    SH_ERR_ACCESS   on permissions error for name
    SH_ERR_EXIST    if skiplist already exists
    SH_ERR_NOMEM    if not enough memory to allocate
    SH_ERR_PATH     if error in name
    SH_ERR_SYS      if system call returns an error
*/
extern sh_status_e shr_sl_create(

    shr_sl_s **sl,              // address of skiplist struct pointer -- not NULL
    char const * const name,    // name of skiplist as a null terminated string -- not NULL
    size_t max_size,            // max memory size limit, or 0 for none
    sl_full_e when_full         // what an add or put does when the skiplist is full

)   {

    if ( sl == NULL ||
         name == NULL ||
         ( max_size != 0 && ( max_size & ( PAGE_SIZE - 1 ) ) ) ||
         ( when_full != SL_FAIL_WHEN_FULL && when_full != SL_EVICT_LOW &&
           when_full != SL_EVICT_HIGH ) ) {

        return SH_ERR_ARG;
    }

    sh_status_e status = perform_name_validations( name, NULL );
    if ( status == SH_ERR_STATE ) {

        return SH_ERR_EXIST;
    }

    if ( status != SH_ERR_EXIST ) {

        return status;
    }

    status = create_hidden_object( (shr_base_s**) sl, sizeof(shr_sl_s), name, SLVERSION );
    if ( status ) {

        return status;
    }

    status = format_as_skiplist( *sl, max_size, when_full );
    if ( status == SH_OK ) {

        // only a complete skiplist can be opened
        status = publish_object( (shr_base_s*) *sl, name, SHSL, sizeof(SHSL) - 1 );
    }

    if ( status ) {

        discard_object( (shr_base_s**) sl );

    } else {

        (*sl)->head = (*sl)->current->array[ SL_HEAD ];
        (*sl)->mode = (sl_full_e) (*sl)->current->array[ SL_MODE ];
    }

    return status;
}


/*
    shr_sl_when_full -- returns what an add or put does when the skiplist is full
*/
extern sl_full_e shr_sl_when_full(

    shr_sl_s *sl                // pointer to skiplist struct -- not NULL

)   {

    if ( sl == NULL ) {

        return SL_FAIL_WHEN_FULL;
    }

    return sl->mode;
}


/*
    shr_sl_destroy -- destroy skiplist

    Removes the shared memory of the skiplist and releases the handle.  The
    pointer will be NULL on return.  If threads share the handle, call it
    only after every other thread has finished with it.

    returns SH_OK, SH_ERR_ARG if the pointer is NULL, SH_ERR_ACCESS if the
    handle was opened with SL_READ_ONLY, or SH_ERR_SYS
*/
extern sh_status_e shr_sl_destroy(

    shr_sl_s **sl               // address of skiplist struct pointer -- not NULL

)   {

    if ( sl == NULL || *sl == NULL ) {

        return SH_ERR_ARG;
    }

    if ( (*sl)->read_only ) {

        return SH_ERR_ACCESS;
    }

    release_prev_extents( (shr_base_s*) *sl );

    sh_status_e status = release_mapped_memory( (shr_base_s**) sl );

    free( *sl );
    *sl = NULL;

    return status;
}


/*
    shr_sl_open_mode -- open shared memory skiplist using name

    The skiplist must already exist.

    With SL_READ_ONLY, the calls that change the skiplist (add, put, remove,
    pop and destroy) fail with SH_ERR_ACCESS on this handle; get, next and
    count work as usual.  The mode belongs to the handle and is advisory:
    the memory is still mapped for writing, and any process allowed to open
    the skiplist can open it for writing instead.  It guards against
    mistakes, not against a hostile process.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if pointer to skiplist struct or name is NULL, or mode
                    is not valid
    SH_ERR_NOMEM    failed memory allocation
    SH_ERR_ACCESS   on permissions error for name
    SH_ERR_EXIST    if skiplist does not already exist
    SH_ERR_PATH     if error in name
    SH_ERR_STATE    if not a skiplist, or of another layout version
    SH_ERR_SYS      if system call returns an error
*/
extern sh_status_e shr_sl_open_mode(

    shr_sl_s **sl,              // address of skiplist struct pointer -- not NULL
    char const * const name,    // name of skiplist as a null terminated string -- not NULL
    sl_open_e mode              // SL_READ_WRITE or SL_READ_ONLY

)   {

    if ( sl == NULL || name == NULL ||
         ( mode != SL_READ_WRITE && mode != SL_READ_ONLY ) ) {

        return SH_ERR_ARG;
    }

    size_t size = 0;
    sh_status_e status = perform_name_validations( name, &size );
    if ( status ) {

        return status;
    }

    status = initialize_skiplist_struct( sl );
    if ( status ) {

        return status;
    }

    status = map_shared_memory( (shr_base_s**) sl, name, size );
    if ( status ) {

        return status;
    }

    if ( !is_valid_skiplist( *sl ) ) {

        shr_sl_close( sl );
        return SH_ERR_STATE;
    }

    (*sl)->head = (*sl)->current->array[ SL_HEAD ];
    (*sl)->mode = (sl_full_e) (*sl)->current->array[ SL_MODE ];
    (*sl)->read_only = ( mode == SL_READ_ONLY );

    return SH_OK;
}


/*
    shr_sl_open -- open shared memory skiplist for modification using name

    The same as shr_sl_open_mode with SL_READ_WRITE.
*/
extern sh_status_e shr_sl_open(

    shr_sl_s **sl,              // address of skiplist struct pointer -- not NULL
    char const * const name     // name of skiplist as a null terminated string -- not NULL

)   {

    return shr_sl_open_mode( sl, name, SL_READ_WRITE );
}


/*
    shr_sl_is_read_only -- returns true if the handle was opened with SL_READ_ONLY
*/
extern bool shr_sl_is_read_only(

    shr_sl_s *sl                // pointer to skiplist struct -- not NULL

)   {

    return sl != NULL && sl->read_only;
}


/*
    shr_sl_close -- close shared memory skiplist

    Releases the handle; the pointer will be NULL on return.  If threads
    share the handle, call it only after every other thread has finished
    with it.

    returns sh_status_e:

    SH_OK       on success
    SH_ERR_ARG  if pointer to skiplist struct is NULL
*/
extern sh_status_e shr_sl_close(

    shr_sl_s **sl               // address of skiplist struct pointer -- not NULL

)   {

    if ( sl == NULL || *sl == NULL ) {

        return SH_ERR_ARG;
    }

    close_base( (shr_base_s*) *sl );

    free( *sl );
    *sl = NULL;

    return SH_OK;
}


/*
    shr_sl_add -- add a key/value pair if the key is not present

    returns sh_status_e:

    SH_OK               on success
    SH_ERR_ARG          if pointer to skiplist struct, key, or value is NULL,
                        or key length or value length equals 0
    SH_ERR_CONFLICT     if the key is already present
    SH_ERR_NOMEM        not enough memory, and none could be evicted
    SH_ERR_LIMIT        the skiplist is full and the key would be evicted
                        before any present
    SH_ERR_ACCESS       the handle was opened with SL_READ_ONLY
*/
extern sh_status_e shr_sl_add(

    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void *value,                // pointer to value -- not NULL
    size_t vlength              // length of value -- greater than 0

)   {

    if ( sl == NULL || key == NULL || klength == 0 || value == NULL || vlength == 0 ) {

        return SH_ERR_ARG;
    }

    if ( sl->read_only ) {

        return SH_ERR_ACCESS;
    }

    guard_sl_memory( sl );
    sh_status_e status = store_pair( sl, key, klength, value, vlength, NULL, NULL, NULL );
    unguard_sl_memory( sl );

    return status;
}


/*
    shr_sl_put -- add a key/value pair, or replace the value of a present key

    If the key was present, the value replaced is copied into the buffer and
    item.value points to it; if it was inserted, item.value is NULL.

    returns sl_item_s, where status is:

    SH_OK               on success
    SH_ERR_ARG          if pointer to skiplist struct, key, or value is NULL,
                        key length or value length equals 0, or buffer
                        address or buff_size pointer is NULL
    SH_ERR_NOMEM        not enough memory, and none could be evicted, or no
                        buffer for the value replaced; nothing was stored
    SH_ERR_LIMIT        the skiplist is full and the key would be evicted
                        before any present
    SH_ERR_ACCESS       the handle was opened with SL_READ_ONLY
*/
extern sl_item_s shr_sl_put(

    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void *value,                // pointer to value -- not NULL
    size_t vlength,             // length of value -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL

)   {

    if ( sl == NULL || key == NULL || klength == 0 || value == NULL || vlength == 0 ||
         !valid_buffer( buffer, buff_size ) ) {

        return (sl_item_s) { .status = SH_ERR_ARG };
    }

    if ( sl->read_only ) {

        return (sl_item_s) { .status = SH_ERR_ACCESS };
    }

    sl_item_s old = { .status = SH_OK };
    uint8_t *copy;
    if ( key_apart_from_buffer( &key, klength, *buffer, *buff_size, &copy ) != SH_OK ) {

        return (sl_item_s) { .status = SH_ERR_NOMEM };
    }

    guard_sl_memory( sl );
    sh_status_e status = store_pair( sl, key, klength, value, vlength, &old, buffer, buff_size );
    unguard_sl_memory( sl );
    free( copy );

    if ( status != SH_OK ) {

        return (sl_item_s) { .status = status };
    }

    return old;
}


/*
    shr_sl_get -- copies the value of a key into the buffer

    The buffer is reallocated if it is too small; item.value points to the
    value in it, and item.token identifies the value (a later put gives a
    different one).

    returns sl_item_s, where status is:

    SH_OK               the value is returned
    SH_ERR_ARG          invalid argument
    SH_ERR_NO_MATCH     the key is not present
    SH_ERR_NOMEM        the buffer could not be allocated
*/
extern sl_item_s shr_sl_get(

    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL

)   {

    if ( sl == NULL || key == NULL || klength == 0 || !valid_buffer( buffer, buff_size ) ) {

        return (sl_item_s) { .status = SH_ERR_ARG };
    }

    uint8_t *copy;
    if ( key_apart_from_buffer( &key, klength, *buffer, *buff_size, &copy ) != SH_OK ) {

        return (sl_item_s) { .status = SH_ERR_NOMEM };
    }

    guard_sl_memory( sl );
    sl_item_s item = get_key( sl, key, klength, buffer, buff_size );
    unguard_sl_memory( sl );
    free( copy );

    return item;
}


/*
    shr_sl_remove -- removes a key, copying its value into the buffer

    returns sl_item_s, where status is:

    SH_OK               the key was removed, its value is returned
    SH_ERR_ARG          invalid argument
    SH_ERR_NO_MATCH     the key is not present
    SH_ERR_NOMEM        the key was removed, but the buffer for its value
                        could not be allocated
    SH_ERR_ACCESS       the handle was opened with SL_READ_ONLY
*/
extern sl_item_s shr_sl_remove(

    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL

)   {

    if ( sl == NULL || key == NULL || klength == 0 || !valid_buffer( buffer, buff_size ) ) {

        return (sl_item_s) { .status = SH_ERR_ARG };
    }

    if ( sl->read_only ) {

        return (sl_item_s) { .status = SH_ERR_ACCESS };
    }

    guard_sl_memory( sl );
    sl_item_s item = remove_key( sl, key, klength, buffer, buff_size );
    unguard_sl_memory( sl );

    return item;
}


/*
    shr_sl_next -- returns the first key after a key, with its value

    With key NULL it returns the first key.  With SL_INCLUSIVE, key itself
    is returned if present.  item.key and item.klength give the key, in the
    buffer; pass them back to go on.  With SL_KEYS_ONLY the value is not
    copied: item.value is NULL and item.vlength gives its length.

    Nothing is held between calls.  Keys come back in increasing order; a
    key present for a whole walk is returned, with a value it had during
    the walk; a key added or removed meanwhile may or may not be.

    returns sl_item_s, where status is:

    SH_OK               a key is returned
    SH_ERR_EMPTY        there is no key after it
    SH_ERR_ARG          invalid argument
    SH_ERR_NOMEM        the buffer could not be allocated
*/
extern sl_item_s shr_sl_next(

    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // key to start after, or NULL for the first
    size_t klength,             // length of key, 0 if key is NULL
    int flags,                  // SL_INCLUSIVE, SL_KEYS_ONLY, or 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL

)   {

    if ( sl == NULL || ( key == NULL ) != ( klength == 0 ) ||
         ( flags & ~( SL_INCLUSIVE | SL_KEYS_ONLY ) ) || !valid_buffer( buffer, buff_size ) ) {

        return (sl_item_s) { .status = SH_ERR_ARG };
    }

    target_s t = { .bound = -1 };
    uint8_t *start = NULL;

    if ( key != NULL ) {

        // the key may be in the buffer the copy goes to
        start = malloc( klength );
        if ( start == NULL ) {

            return (sl_item_s) { .status = SH_ERR_NOMEM };
        }

        memcpy( start, key, klength );
        key_target( &t, start, klength );
        t.after = !( flags & SL_INCLUSIVE );
    }

    guard_sl_memory( sl );
    sl_item_s item = next_key( sl, &t, ( flags & SL_KEYS_ONLY ) != 0, buffer, buff_size );
    unguard_sl_memory( sl );

    free( start );
    return item;
}


/*
    shr_sl_pop -- removes the smallest or the largest key

    item.key and item.klength give the key, and item.value the value, in the
    buffer.  The key removed was at that end at some moment during the call.

    returns sl_item_s, where status is:

    SH_OK               a key was removed and is returned
    SH_ERR_EMPTY        the skiplist is empty
    SH_ERR_ARG          invalid argument
    SH_ERR_NOMEM        a key was removed, but the buffer for it could not
                        be allocated
    SH_ERR_ACCESS       the handle was opened with SL_READ_ONLY
*/
extern sl_item_s shr_sl_pop(

    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    sl_end_e end,               // SL_LOW or SL_HIGH
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL

)   {

    if ( sl == NULL || ( end != SL_LOW && end != SL_HIGH ) || !valid_buffer( buffer, buff_size ) ) {

        return (sl_item_s) { .status = SH_ERR_ARG };
    }

    if ( sl->read_only ) {

        return (sl_item_s) { .status = SH_ERR_ACCESS };
    }

    sl_item_s item = { .status = SH_OK };

    guard_sl_memory( sl );
    item.status = take_end( sl, end, NULL, &item, buffer, buff_size, NULL, NULL );
    unguard_sl_memory( sl );

    return item;
}


/*
    shr_sl_count -- returns the number of keys, or -1 for a NULL pointer

    The count is raised after a key is linked and lowered when it is
    removed, so while calls are in progress it may differ briefly from the
    keys a walk would find.
*/
extern long shr_sl_count(

    shr_sl_s *sl                // pointer to skiplist struct -- not NULL

)   {

    long result = -1;

    if ( sl != NULL ) {

        guard_sl_memory( sl );

        result = ALOAD( &sl->current->array[ COUNT ] );

        unguard_sl_memory( sl );
    }

    return result;
}


/*
    shr_sl_is_valid -- returns true if name is a skiplist of this layout
*/
extern bool shr_sl_is_valid(

    char const * const name     // name of skiplist as a null terminated string -- not NULL

)   {

    size_t size = 0;
    sh_status_e status = perform_name_validations( name, &size );
    if ( status != SH_OK ) {

        return false;
    }

    int fd = shm_open( name, O_RDONLY, FILE_MODE );
    if ( fd < 0 ) {

        return false;
    }

    long *array = mmap( 0, size, PROT_READ, MAP_SHARED, fd, 0 );
    if ( array == (void*) -1 ) {

        close( fd );
        return false;
    }

    bool valid = memcmp( &array[ OBJ ], SHSL, sizeof(SHSL) - 1 ) == 0 &&
                 array[ VERSION ] == SLVERSION;

    munmap( array, size );
    close( fd );
    return valid;
}

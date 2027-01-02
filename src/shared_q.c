/*
The MIT License (MIT)

Copyright (c) 2015-2023 Bryan Karr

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


#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <semaphore.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <shared_q.h>
#include "shared_int.h"



#define SHRQ "shrq"


// define functional flags
#define FLAG_ACTIVATED 1
#define FLAG_DISCARD_EXPIRED 2          // discard items that exceed timelimit
#define FLAG_LIFO_ON_LEVEL 4            // adaptive LIFO based on depth level
#define FLAG_EVNT_INIT 8                // disable event first item added
#define FLAG_EVNT_LIMIT 16              // event max depth reached
#define FLAG_EVNT_TIME 32               // event max time limit reached
#define FLAG_EVNT_LEVEL 64              // event depth level reached
#define FLAG_EVNT_EMPTY 128             // event last item on queue removed
#define FLAG_EVNT_NONEMPTY 256          // event item added to empty queue



// define useful integer constants (mostly sizes and offsets)
enum shr_q_constants
{

    QVERSION = 4,           // queue memory layout version - items carry sequence numbers
    NODE_SIZE = 4,          // node slot count
    EVENT_OFFSET = 2,       // offset in node for event, in the event queue
    SEQ_OFFSET = 2,         // offset in node for sequence number, in the item
                            // queue, or for depth, in the stack
    VALUE_OFFSET = 3,       // offset in node for data slot for queued item

};


// define data header layout offsets
enum shr_q_data
{

    DATA_SLOTS = 0,         // total data slots (including header)
    TM_SEC,                 // offset for data timestamp seconds value
    TM_NSEC,                // offset for data timestamp nanoseconds value
    UID,                    // offset of unique id
    TYPE,                   // offset of type indicator
    VEC_CNT,                // offset for vector count
    DATA_LENGTH,            // offset for data length
    DATA_HDR,               // data header length

};


// define queue header slot offsets
enum shr_q_disp
{

    EVENT_TAIL = BASE,              // event queue tail
    EVENT_TL_CNT,                   // event queue tail counter
    TAIL,                           // item queue tail
    TAIL_CNT,                       // item queue tail counter
    TS_SEC,                         // timestamp of last add in seconds
    TS_NSEC,                        // timestamp of last add in nanoseconds
    LISTEN_PID,                     // arrival notification process id
    LISTEN_SIGNAL,                  // arrival notification signal
    LIMIT_SEC,                      // time limit interval in seconds
    LIMIT_NSEC,                     // time limit interval in nanoseconds
    EVENT_HEAD,                     // event queue head
    EVENT_HD_CNT,                   // event queue head counter
    NOTIFY_PID,                     // event notification process id
    NOTIFY_SIGNAL,                  // event notification signal
    HEAD,                           // item queue head
    HEAD_CNT,                       // item queue head counter
    EMPTY_SEC,                      // time q last empty in seconds
    EMPTY_NSEC,                     // time q last empty in nanoseconds
    DEQ_SEM,                        // deq semaphore
    ENQ_SEM = (DEQ_SEM + 4),        // enq semaphore
    CALL_PID = (ENQ_SEM + 4),       // demand call notification process id
    CALL_SIGNAL,                    // demand call notification signal
    CALL_BLOCKS,                    // count of blocked remove calls
    CALL_UNBLOCKS,                  // count of unblocked remove calls
    TARGET_SEC,                     // target CoDel delay in seconds
    TARGET_NSEC,                    // target CoDel time limit in nanoseconds
    STACK_HEAD,                     // head of stack for adaptive LIFO
    STACK_HD_CNT,                   // head of stack counter
    LEVEL,                          // queue depth event level
    MAX_DEPTH,                      // queue max depth limit
    EVNT_SEM,                       // event semaphore
    PRODS = (EVNT_SEM + 4),         // count of shr_q_prod calls, only goes up
    AVAIL,                          // next avail free slot
    HDR_END = (AVAIL + 13),         // end of queue header

};


/*
    queue structure
*/
struct shr_q
{

    BASEFIELDS;
    sq_mode_e mode;

};


/*
================================================================================

    private functions

================================================================================
*/


static sh_status_e format_as_queue(

    shr_q_s *q,             // pointer to queue struct -- not NULL
    unsigned int max_depth, // max depth allowed at which add of an item blocks
    sq_mode_e mode          // read/write mode

)   {

    init_data_allocator( (shr_base_s*)q, HDR_END );
    q->mode = mode;
    long *array = q->current->array;

    int rc = sem_init( (sem_t*)&array[ DEQ_SEM ], 1, 0 );

    if ( rc < 0 ) {

        return SH_ERR_NOSUPPORT;
    }

    if ( max_depth == 0 ) {

        max_depth = SEM_VALUE_MAX;
    }

    array[ MAX_DEPTH ] = max_depth;
    rc = sem_init( (sem_t*)&array[ ENQ_SEM ], 1, max_depth );

    if ( rc < 0 ) {

        return SH_ERR_NOSUPPORT;
    }

    rc = sem_init( (sem_t*)&array[ EVNT_SEM ], 1, 0 );

    if ( rc < 0 ) {

        return SH_ERR_NOSUPPORT;
    }

    // init event queue
    prime_list( (shr_base_s*)q, NODE_SIZE, EVENT_HEAD, EVENT_HD_CNT, EVENT_TAIL, EVENT_TL_CNT );

    // init data queue
    prime_list( (shr_base_s*)q, NODE_SIZE, HEAD, HEAD_CNT, TAIL, TAIL_CNT );
    array[ array[ HEAD ] + SEQ_OFFSET ] = array[ HEAD_CNT ];

    return SH_OK;
}


static inline long calc_data_slots(

    long length

)   {

    long space = DATA_HDR;

    // calculate number of slots needed for data
    space += length >> SZ_SHIFT;

    // account for remainder
    if ( length & REM ) {

        space += 1;
    }

    return space;
}


static long copy_value(

    shr_q_s *q,                     // pointer to queue struct
    void *value,                    // pointer to value data
    long length,                    // length of data
    sh_type_e type,                 // data type
    struct timespec *curr_time      // timestamp for the data

)   {

    if ( q == NULL || value == NULL || length <= 0 ) {

        return 0;
    }

    long space = calc_data_slots( length );
    update_buffer_size( q->current->array, space, sizeof(sh_vec_s) );
    view_s view = alloc_data_slots( (shr_base_s*)q, space );
    long current = view.slot;

    if ( current >= HDR_END ) {

        long *array = view.extent->array;
        array[ current + TM_SEC ] = curr_time->tv_sec;
        array[ current + TM_NSEC ] = curr_time->tv_nsec;
        array[ current + UID ] = AFA( &array[ ID_CNTR ], 1);
        array[ current + TYPE ] = type;
        array[ current + VEC_CNT ] = 1;
        array[ current + DATA_LENGTH ] = length;
        memcpy( &array[ current + DATA_HDR ], value, length );

        /* Ensure all writes are visible before returning slot for publication */
        __atomic_thread_fence(__ATOMIC_RELEASE);
    }

    return current;
}


static long calc_vector_slots(

    sh_vec_s *vector,   // pointer to vector of items -- not NULL
    int vcnt            // count of vector array -- must be >= 2

)   {

    long space = DATA_HDR;

    for( int i = 0; i < vcnt; i++ ) {

        // increment for embedded for type and data length
        space += 2;
        // calculate number of slots needed for data
        space += (vector[i].len >> SZ_SHIFT);

        // account for remainder
        if (vector[i].len & REM) {

            space += 1;
        }
    }

    return space;
}


static long copy_vector(

    shr_q_s *q,                     // pointer to queue struct -- not NULL
    sh_vec_s *vector,               // pointer to vector of items -- not NULL
    int vcnt,                       // count of vector array -- must be >= 2
    sh_type_e type,                 // type represented by vector
    struct timespec *curr_time      // timestamp for the data

)   {

    if ( q == NULL || vector == NULL || vcnt < 2 ) {

        return -1;
    }

    for ( int i = 0; i < vcnt; i++ ) {

        if ( vector[i].type <= 0 ||
             vector[i].len <= 0  ||
             vector[i].base == NULL ) {

            return -1;
        }
    }

    long space = calc_vector_slots( vector, vcnt );
    update_buffer_size( q->current->array, space, vcnt * sizeof(sh_vec_s) );
    view_s view = alloc_data_slots( (shr_base_s*)q, space );
    long current = view.slot;

    if ( current >= HDR_END ) {

        long *array = view.extent->array;
        array[ current + TM_SEC ] = curr_time->tv_sec;
        array[ current + TM_NSEC ] = curr_time->tv_nsec;
        array[ current + UID ] = AFA( &array[ ID_CNTR ], 1);
        array[ current + TYPE ] = type;
        array[ current + VEC_CNT ] = vcnt;
        array[ current + DATA_LENGTH ] = ( space - DATA_HDR ) << SZ_SHIFT;
        long slot = current;
        slot += DATA_HDR;

        for ( int i = 0; i < vcnt; i++ ) {

            array[ slot++ ] = vector[ i ].type;
            array[ slot++ ] = vector[ i ].len;
            memcpy( &array[ slot ], vector[ i ].base, vector[ i ].len );
            slot += vector[ i ].len >> SZ_SHIFT;

            if ( vector[ i ].len & REM ) {

                slot++;
            }
        }

        /* Ensure all writes are visible before returning slot for publication */
        __atomic_thread_fence(__ATOMIC_RELEASE);
    }

    return current;
}


static long queue_depth( shr_q_s *q );


static void signal_arrival(

    shr_q_s *q,
    long prev_count     // items before this one; 0 => added to empty queue

)   {

    long *array = q->current->array;

    if ( array[ LISTEN_SIGNAL ] == 0 || array[ LISTEN_PID ] == 0 ) {

        return;
    }

    union sigval sv = { .sival_int = queue_depth( q ) };

    if ( prev_count == 0 ) {

        (void)sigqueue( array[ LISTEN_PID ], array[ LISTEN_SIGNAL ], sv );

    }

}


static void signal_event(

    shr_q_s *q

)   {

    long *array = q->current->array;

    if ( array[ NOTIFY_PID ] == 0 || array[ NOTIFY_SIGNAL ] == 0 ) {

        return;
    }

    union sigval sv = { 0 };
    (void)sigqueue( array[ NOTIFY_PID ], array[ NOTIFY_SIGNAL ], sv );
}


static void signal_call(

    shr_q_s *q

)   {

    long *array = q->current->array;

    if ( array[ CALL_PID ] == 0 || array[ CALL_SIGNAL ] == 0 ) {

        return;
    }

    union sigval sv = { 0 };
    (void)sigqueue( array[ CALL_PID ], array[ CALL_SIGNAL ], sv );
}


static inline bool is_monitored(

    long *array

)   {

    return ( array[ NOTIFY_SIGNAL ] && array[ NOTIFY_PID ] );
}


static inline bool is_call_monitored(

    long *array

)   {

    return ( array[ CALL_SIGNAL ] && array[ CALL_PID ] );
}


static inline bool is_discard_on_expire(

    long *array

)   {

    return ( array[ FLAGS ] & FLAG_DISCARD_EXPIRED );
}


static inline bool is_adaptive_lifo(

    long *array

)   {

    return ( array[ FLAGS ] & FLAG_LIFO_ON_LEVEL );
}


static inline bool is_codel_active(

    long *array

)   {

    return ( ( array[ TARGET_NSEC ] || array[ TARGET_SEC ] ) &&
             ( array[ LIMIT_NSEC ] || array[ LIMIT_SEC ] ) );
}


static long get_event_flag(

    sq_event_e event

)   {

    switch ( event ) {

        case SQ_EVNT_ALL:

            return ( FLAG_EVNT_INIT | FLAG_EVNT_LIMIT | FLAG_EVNT_EMPTY |
                    FLAG_EVNT_LEVEL | FLAG_EVNT_NONEMPTY | FLAG_EVNT_TIME );

        case SQ_EVNT_INIT:

            return FLAG_EVNT_INIT;

        case SQ_EVNT_LIMIT:

            return FLAG_EVNT_LIMIT;

        case SQ_EVNT_EMPTY:

            return FLAG_EVNT_EMPTY;

        case SQ_EVNT_LEVEL:

            return FLAG_EVNT_LEVEL;

        case SQ_EVNT_NONEMPTY:

            return FLAG_EVNT_NONEMPTY;

        case SQ_EVNT_TIME:

            return FLAG_EVNT_TIME;

        default:

            break;
        }

    return 0;
}


static inline bool event_disabled(

    long *array,
    sq_event_e event

)   {

    return !( array[ FLAGS ] & get_event_flag( event ) );
}


static bool add_event(

    shr_q_s *q,
    sq_event_e event

)   {

    view_s view = { .extent = q->current };

    long *array = view.extent->array;

    if ( event == SQ_EVNT_NONE || event_disabled( array, event ) ) {

        return false;
    }

    // insure event is a one shot by clearing subscription atomically; only
    // another process clearing the same one, not any change of FLAGS, means
    // that the event is not ours to add
    if ( !clear_flag( array, get_event_flag( event ) ) ) {

        return false;
    }

    // allocate queue node
    view = alloc_idx_slots( (shr_base_s*)q );
    if ( view.slot == 0 ) {

        return false;
    }

    array = view.extent->array;
    array[ view.slot + EVENT_OFFSET ] = event;

    // append node to end of queue
    add_end( (shr_base_s*)q, view.slot, EVENT_TAIL );

    // release read of event
    sem_post( (sem_t*) &array[ EVNT_SEM ] );

    return true;
}


static void update_empty_timestamp(

    long *array      // active q array

)   {

    struct timespec curr_time;
    clock_gettime( CLOCK_REALTIME, &curr_time );
    struct timespec last = *(struct timespec *) &array[ EMPTY_SEC ];
    DWORD next = { .low = curr_time.tv_sec, .high = curr_time.tv_nsec };

    while ( timespeccmp(&curr_time, &last, > ) ) {

        if ( DWCAS( (DWORD*) &array[ EMPTY_SEC ], (DWORD*) &last, next ) ) {

            break;
        }

        last = *(struct timespec *) &array[ EMPTY_SEC ];
    }
}


/*
    Crash tolerance (rules C1-C5 in spec/queue_crash.qnt). A process can be
    killed between any two steps of a call, so only the list says what is on
    the queue:

    C1  an item's node carries a sequence number, one more than that of the
        node before it, written before the DWCAS that links it. HEAD_CNT goes
        up by one per remove, so it is the number of the dummy node, and the
        depth is the last node's number less HEAD_CNT. A node on the stack
        carries the depth of the stack from it down
    C2  an add tests its number against HEAD_CNT before it links
    C3  a remove looks at the list to see if there is an item, moves on a TAIL
        left a node behind, and believes "empty" only if HEAD's own node was
        the last one and HEAD has not moved (list_is_empty)
    C4  semaphores only wake sleepers. A call takes a token if there is one,
        BEFORE it looks at the list, and looks whether it got one or not
    C5  a sleeper looks again every RECHECK_SEC, as whoever should have woken
        it may be dead
*/
#define RECHECK_SEC 1


/*
    help_tail -- move a tail on if it is a node behind the end of its list

    returns the slot of the last node, or 0 if the tail was behind or has moved
    on. The tail may not be where the caller saw it last, so a caller that
    cares must compare the slot returned with its own
*/
static long help_tail(

    shr_q_s *q,         // pointer to queue, not NULL
    long tail           // tail slot of list

)   {

    long *array = q->current->array;
    DWORD before = { .low = ALOAD( &array[ tail ] ),
                     .high = ALOAD( &array[ tail + 1 ] ) };
    long last = before.low;
    view_s view = insure_in_range( (shr_base_s*) q, last );
    long *node = view.extent->array;
    DWORD after = { .low = ALOAD( &node[ last ] ),
                    .high = ALOAD( &node[ last + 1 ] ) };

    if ( after.low == before.low || (long) after.low < HDR_END ) {

        // at the end, or no longer the last node: the tail has moved on
        return ( after.low == before.low ) ? last : 0;
    }

    (void) DWCAS( (DWORD*) &array[ tail ], &before, after );
    return 0;
}


/*
    list_is_empty -- was the node that a head named the last of its list (C3)

    The node looked behind must be that very node: if an add has moved the tail
    on since the caller compared the two, the end of the list is an item (spec/
    queue_crash.qnt, new_other_node). And the head must not have moved: its
    node may have been removed, reused, and be the last of a list that is not
    empty (new_no_recheck). Each read is at least as new as the one before.

    returns true if empty, otherwise, false: look again
*/
static bool list_is_empty(

    shr_q_s *q,         // pointer to queue, not NULL
    long first,         // head slot of list, its counter in the next
    long tail,          // tail slot of list
    long head,          // head as read, after the counter
    long gen            // counter as read

)   {

    if ( help_tail( q, tail ) != head ) {

        return false;
    }

    ORDER_READS();
    return ALOAD( &q->current->array[ first + 1 ] ) == gen;
}


/*
    list_depth -- number of items on the item queue at one moment, from the
    list itself (C1), with those on the stack if with_stack is true
*/
static long list_depth(

    shr_q_s *q,         // pointer to queue, not NULL
    bool with_stack     // count the stack too

)   {

    while ( true ) {

        long *array = q->current->array;
        long head_cnt = ALOAD( &array[ HEAD_CNT ] );
        long stack_cnt = ALOAD( &array[ STACK_HD_CNT ] );
        long top = ALOAD( &array[ STACK_HEAD ] );
        long tail_cnt = ALOAD( &array[ TAIL_CNT ] );
        long last = ALOAD( &array[ TAIL ] );
        long depth = 0;

        view_s view = insure_in_range( (shr_base_s*) q, last + SEQ_OFFSET );
        depth = ALOAD( &view.extent->array[ last + SEQ_OFFSET ] ) - head_cnt;

        if ( ALOAD( &view.extent->array[ last ] ) != last ) {

            depth++;    // linked, but the tail not yet moved on
        }

        if ( with_stack && top != 0 ) {

            view = insure_in_range( (shr_base_s*) q, top + SEQ_OFFSET );
            depth += ALOAD( &view.extent->array[ top + SEQ_OFFSET ] );
        }

        ORDER_READS();

        if ( ALOAD( &array[ HEAD_CNT ] ) == head_cnt &&
             ALOAD( &array[ TAIL_CNT ] ) == tail_cnt &&
             ALOAD( &array[ TAIL ] ) == last &&
             ALOAD( &array[ STACK_HD_CNT ] ) == stack_cnt &&
             ALOAD( &array[ STACK_HEAD ] ) == top ) {

            return depth;
        }

        SPIN_PAUSE();
    }
}


/*
    queue_depth -- number of items on the item queue and the stack at one
    moment
*/
static long queue_depth(

    shr_q_s *q          // pointer to queue, not NULL

)   {

    return list_depth( q, true );
}


/*
    stack_depth -- number of items on the stack
*/
static long stack_depth(

    shr_q_s *q          // pointer to queue, not NULL

)   {

    while ( true ) {

        long *array = q->current->array;
        long cnt = ALOAD( &array[ STACK_HD_CNT ] );
        long top = ALOAD( &array[ STACK_HEAD ] );

        if ( top == 0 ) {

            return 0;
        }

        view_s view = insure_in_range( (shr_base_s*) q, top + SEQ_OFFSET );
        long depth = ALOAD( &view.extent->array[ top + SEQ_OFFSET ] );
        ORDER_READS();

        if ( ALOAD( &array[ STACK_HD_CNT ] ) == cnt ) {

            return depth;
        }

        SPIN_PAUSE();
    }
}


/*
    Was the queue empty?  (rules N1-N3 in spec/queue_signal.qnt)

    An add learns it after it has linked its item, so it must not count items
    added since: of two processes that add to an empty queue at once, each
    would count the other's, and neither would tell the listener.

    N1  an add to the item queue counts only the items ahead of its own, its
        sequence number less HEAD_CNT, less one, and not the stack
    N2  a push on the stack counts the items below its own and, if there are
        none, those on the item queue
    N3  HEAD_CNT is read at least as new as the link, and a remove that finds
        the queue empty reads the links at least as new as HEAD. That takes a
        full fence, which ORDER_READS() is on ARM and the DWCAS before it is
        on x86_64

    A queue that is emptied just after the link can be taken for empty, so
    there can be a signal too many, but never one too few.
*/


/*
    lifo_add -- push node on the stack

    returns depth of the queue with it, or 0 if the queue is full
*/
static long lifo_add(

    shr_q_s *q,         // pointer to queue struct -- not NULL
    long slot,          // slot reference
    long *ahead         // out: 0 or less if the queue was empty (N2)

)   {

    view_s view = insure_in_range( (shr_base_s*) q, slot );
    atomictype *array = (atomictype*) view.extent->array;

    DWORD stack_before;
    DWORD stack_after;
    long depth;
    long below;

    do {

        depth = queue_depth( q ) + 1;

        if ( depth > (long) array[ MAX_DEPTH ] ) {

            return 0;
        }

        stack_before.high = ALOAD( &array[ STACK_HD_CNT ] );
        stack_before.low = ALOAD( &array[ STACK_HEAD ] );
        below = 0;

        if ( stack_before.low != 0 ) {

            view = insure_in_range( (shr_base_s*) q,
                                    stack_before.low + SEQ_OFFSET );
            below = ALOAD( &view.extent->array[ stack_before.low + SEQ_OFFSET ] );
        }

        array[ slot ] = stack_before.low;
        array[ slot + 1 ] = stack_before.high;
        array[ slot + SEQ_OFFSET ] = below + 1;
        stack_after.low = slot;
        stack_after.high = stack_before.high + 1;

    } while ( !DWCAS( (DWORD*) &array[ STACK_HEAD ], &stack_before, stack_after ) );

    ORDER_READS();      // N3
    *ahead = below > 0 ? below : list_depth( q, false );
    return depth;
}


static void post_process_enq(

    shr_q_s *q,         // pointer to queue, not NULL
    long count,         // prev count on queue
    long depth,         // depth with the item when it was linked
    DWORD curr_time     // current item time stamp

)   {

    long *array = q->current->array;

    if ( count == 0 ) {

        // queue emptied
        update_empty_timestamp( array );
    }

    bool need_signal = false;

    if ( !( array[ FLAGS ] & FLAG_ACTIVATED ) ) {

        if ( set_flag( array, FLAG_ACTIVATED ) ) {

            need_signal |= add_event( q, SQ_EVNT_INIT );
        }
    }

    if ( count == 0 ) {

        need_signal |= add_event( q, SQ_EVNT_NONEMPTY );
    }

    if ( depth >= array[ MAX_DEPTH ] ) {

        need_signal |= add_event( q, SQ_EVNT_LIMIT );
    }

    if ( need_signal && is_monitored( array ) ) {

        signal_event( q );
    }

    // update last add timestamp
    struct timespec prev_time = *(struct timespec*) &array[ TS_SEC ];
    (void) DWCAS( (DWORD*) &array[ TS_SEC ], (DWORD*) &prev_time, curr_time );
}


/*
    fifo_add -- append node to end of the item queue: add_end, with the node's
    sequence number set (C1) and the depth limit tested (C2)

    returns depth of the queue with it, or 0 if the queue is full
*/
static long fifo_add(

    shr_q_s *q,         // pointer to queue, not NULL
    long slot,          // slot reference
    long *ahead         // out: 0 or less if the queue was empty (N1)

)   {

    view_s view = insure_in_range( (shr_base_s*) q, slot );
    atomictype *node = (atomictype*) view.extent->array;
    atomictype *array = node;
    long gen = AFA( &array[ ID_CNTR ], 1 );
    node[ slot ] = slot;
    node[ slot + 1 ] = gen;
    DWORD next_after = { .low = slot, .high = gen };

    while ( true ) {

        DWORD tail_before = { .low = ALOAD( &array[ TAIL ] ),
                              .high = ALOAD( &array[ TAIL_CNT ] ) };
        long last = tail_before.low;
        view = insure_in_range( (shr_base_s*) q, last + SEQ_OFFSET );
        atomictype *prev = (atomictype*) view.extent->array;

        if ( ALOAD( &prev[ last ] ) == last ) {

            long seq = ALOAD( &prev[ last + SEQ_OFFSET ] ) + 1;
            long depth = seq - ALOAD( &array[ HEAD_CNT ] ) + stack_depth( q );

            if ( depth > (long) array[ MAX_DEPTH ] ) {

                ORDER_READS();

                if ( ALOAD( &array[ TAIL ] ) == last &&
                     ALOAD( &array[ TAIL_CNT ] ) == tail_before.high ) {

                    return 0;
                }

                continue;   // last was reused, and seq not a number of ours
            }

            node[ slot + SEQ_OFFSET ] = seq;

            if ( DWCAS( (DWORD*) &prev[ last ], &tail_before, next_after ) ) {

                (void) DWCAS( (DWORD*) &array[ TAIL ], &tail_before, next_after );
                ORDER_READS();      // N3
                *ahead = seq - ALOAD( &array[ HEAD_CNT ] ) - 1;
                return depth;
            }

        } else {

            (void) help_tail( q, TAIL );
        }

        SPIN_PAUSE();
    }
}


static sh_status_e enq_data(

    shr_q_s *q,         // pointer to queue, not NULL
    long data_slot,     // data to be added to queue
    DWORD curr_time,    // timestamp of the data
    long *prev_count    // out: items before this one

)   {

    long *array = q->current->array;

    // allocate queue node
    view_s view = alloc_idx_slots( (shr_base_s*) q );

    if ( view.slot == 0 ) {

        free_data_slots( (shr_base_s*) q, data_slot );
        return SH_ERR_NOMEM;
    }

    long node = view.slot;
    array = view.extent->array;

    // point queue node to data slot
    array[ node + VALUE_OFFSET ] = data_slot;

    long depth;
    long count = 0;     // items before this one, 0 if the queue was empty

    if ( is_adaptive_lifo( array ) && queue_depth( q ) >= array[ LEVEL ] ) {

        depth = lifo_add( q, node, &count );

    } else {

        depth = fifo_add( q, node, &count );
    }

    if ( depth == 0 ) {

        add_end( (shr_base_s*) q, node, FREE_TAIL );
        free_data_slots( (shr_base_s*) q, data_slot );
        return SH_ERR_LIMIT;
    }

    if ( count < 0 ) {      // removed already

        count = 0;
    }

    *prev_count = count;

    post_process_enq( q, count, depth, curr_time );

    release_prev_extents( (shr_base_s*) q );

    return SH_OK;
}


static sh_status_e enq(

    shr_q_s *q,         // pointer to queue, not NULL
    void *value,        // pointer to item, not NULL
    size_t length,      // length of item
    sh_type_e type,     // data type
    long *prev_count    // out: items before this one

)   {

    if ( q == NULL || value == NULL || length <= 0 ) {

        return SH_ERR_ARG;
    }

    struct timespec curr_time;
    clock_gettime( CLOCK_REALTIME, &curr_time );

    // allocate space and copy value
    long data_slot = copy_value( q, value, length, type, &curr_time );

    if ( data_slot == 0 ) {

        return SH_ERR_NOMEM;
    }

    if ( data_slot < HDR_END ) {

        return SH_ERR_STATE;
    }

    DWORD timestamp = { .low = curr_time.tv_sec, .high = curr_time.tv_nsec };
    return enq_data( q, data_slot, timestamp, prev_count );
}


static sh_status_e enqv(

    shr_q_s *q,         // pointer to queue struct -- not NULL
    sh_vec_s *vector,   // pointer to vector of items -- not NULL
    int vcnt,           // count of vector array -- must be >= 2
    sh_type_e type,     // data type represented by vector
    long *prev_count    // out: items before this one

)   {

    if ( q == NULL || vector == NULL || vcnt < 2 ) {

        return SH_ERR_ARG;
    }

    struct timespec curr_time;
    clock_gettime( CLOCK_REALTIME, &curr_time );

    long data_slot;
    // allocate space and copy vector
    data_slot = copy_vector( q, vector, vcnt, type, &curr_time );

    if ( data_slot < 0 ) {

        return SH_ERR_ARG;
    }

    if ( data_slot == 0 ) {

        return SH_ERR_NOMEM;
    }

    if ( data_slot < HDR_END ) {

        return SH_ERR_STATE;
    }

    DWORD timestamp = { .low = curr_time.tv_sec, .high = curr_time.tv_nsec };
    return enq_data( q, data_slot, timestamp, prev_count );
}


static long next_item(

    shr_q_s *q,          // pointer to queue
    long slot

)   {

    view_s view = insure_in_range( (shr_base_s*) q, slot );

    if ( view.slot == 0 ) {

        return 0;
    }

    long *array = view.extent->array;
    long next = array[ slot ];

    if ( next == 0 ) {

        return 0;
    }

    if ( next == slot ) {

        // node points to itself: it is the last node, there is no next item
        return 0;

    }

    view = insure_in_range( (shr_base_s*) q, next + VALUE_OFFSET );

    if ( view.slot == 0 ) {

        return 0;
    }

    array = view.extent->array;

    if ( next < HDR_END ) {

        return 0;
    }

    return array[next + VALUE_OFFSET];
}


static bool item_exceeds_limit(

    shr_q_s *q,                     // pointer to queue
    long item_slot,                 // array index for item
    struct timespec *timelimit,     // expiration timelimit
    struct timespec *curr_time      // current time

)   {

    if ( q == NULL || item_slot < HDR_END || timelimit == NULL ) {

        return false;
    }

    if ( timelimit->tv_sec == 0 && timelimit->tv_nsec == 0 ) {

        return false;
    }

    view_s view = insure_in_range( (shr_base_s*) q, item_slot );
    if ( view.slot != item_slot ) {

        return false;
    }

    long *array = view.extent->array;
    struct timespec diff = { 0, 0 };
    struct timespec *item = (struct timespec *) &array[ item_slot + TM_SEC ];
    timespecsub( curr_time, item, &diff );
    return timespeccmp( &diff, timelimit, > );
}

static bool item_exceeds_delay(

    shr_q_s *q,                     // pointer to queue
    long item_slot,                 // array index for item
    long *array                     // array to access

)   {

    if ( q == NULL || item_slot < HDR_END || array == NULL ) {

        return false;
    }

    struct timespec current;
    clock_gettime( CLOCK_REALTIME, &current );
    if ( is_codel_active( array ) ) {

        struct timespec intrvl = { 0 };
        struct timespec last = *(struct timespec*) &array[ EMPTY_SEC ];

        if ( last.tv_sec == 0 ) {

            return item_exceeds_limit(q, item_slot,
                                      (struct timespec*) &array[ LIMIT_SEC ],
                                      &current );
        }

        timespecsub( &current, (struct timespec*) &array[ LIMIT_SEC ], &intrvl );

        if ( timespeccmp( &last, &intrvl, < ) ) {

            return item_exceeds_limit(q, item_slot,
                                      (struct timespec*) &array[ TARGET_SEC ],
                                      &current );
        }
    }

    return item_exceeds_limit( q, item_slot,
                               (struct timespec*) &array[ LIMIT_SEC ],
                               &current );
}


static void clear_empty_timestamp(

    long *array      // active q array

)   {

    struct timespec last =
        *(struct timespec *) &array[ EMPTY_SEC ];

    DWORD next = { .high = 0, .low = 0 };

    while ( !DWCAS( (DWORD*) &array[ EMPTY_SEC ], (DWORD*) &last, next ) ) {

        last = *(struct timespec * volatile) &array[ EMPTY_SEC ];
    }
}


// bytes of an item that are copied to the buffer, the vector after them aside
static inline long copied_size(

    long slots          // slots of the item's block

)   {

    return ( slots << SZ_SHIFT ) - sizeof(long);
}


static sh_status_e resize_buffer(

    void **buffer,      // address of buffer pointer -- not NULL
    size_t *buff_size,  // pointer to length of buffer -- not NULL
    long slots,         // slots of the item's block
    long vcnt           // number of its fields

)   {

    long total = copied_size( slots ) + vcnt * sizeof(sh_vec_s);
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


static void initialize_item_vector(

    sq_item_s *item     // pointer to item -- not NULL

)   {

    uint8_t *current = (uint8_t*) item->value;

    for ( int i = 0; i < item->vcount; i++ ) {

        item->vector[ i ].type = (sh_type_e) *(long*) current;
        current += sizeof(long);
        item->vector[ i ].len = *(long*) current;
        current += sizeof(long);
        item->vector[ i ].base = current;

        if ( item->vector[ i ].len <= sizeof(long) ) {

            current += sizeof(long);

        } else {

            current += ( item->vector[ i ].len >> SZ_SHIFT ) << SZ_SHIFT;

            if ( item->vector[ i ].len & REM ) {

                current += sizeof(long);
            }
        }
    }
}


/*
    reserve_buffer -- makes the buffer large enough for an item still on its list

    An item is taken off its list only when nothing can fail any more, so that
    one for which there is no memory stays for the next remove. The block may be
    freed and reused at any moment, so what it says of its size is used only if
    the list's head and its counter are afterwards still what they were: of two
    plain loads the head may be the older one on ARM. The head is looked at first:
    if the counter were, the same node could come back to the head between the two
    looks (spec/queue_reserve_wm.qnt, qrs_lifo_cnt_first).

    returns sh_status_e:

    SH_OK           the item is mapped, and the buffer is large enough for it
    SH_RETRY        the head has moved
    SH_ERR_NOMEM    no memory for the buffer, or to map the item
*/
static sh_status_e reserve_buffer(

    shr_q_s *q,         // pointer to queue -- not NULL
    long data_slot,     // data item index, as read from the first node
    long first,         // HEAD or STACK_HEAD, its counter in the next
    long head,          // head as read, before the node it names
    long gen,           // counter as read, before the node
    void **buffer,      // address of buffer pointer -- not NULL
    size_t *buff_size   // pointer to length of buffer -- not NULL

)   {

    if ( data_slot < HDR_END ) {

        return SH_RETRY;
    }

    view_s view = insure_in_range( (shr_base_s*) q, data_slot + DATA_HDR - 1 );
    long slots = 0;
    long vcnt = 0;

    if ( view.slot != 0 ) {

        slots = ALOAD( &view.extent->array[ data_slot + DATA_SLOTS ] );
        vcnt = ALOAD( &view.extent->array[ data_slot + VEC_CNT ] );
    }

    ORDER_READS();      // as in read_first_item

    if ( ALOAD( &q->current->array[ first ] ) != head ||
         ALOAD( &q->current->array[ first + 1 ] ) != gen ) {

        return SH_RETRY;
    }

    if ( view.slot == 0 ||
         insure_in_range( (shr_base_s*) q, data_slot + slots - 1 ).slot == 0 ) {

        return SH_ERR_NOMEM;
    }

    return resize_buffer( buffer, buff_size, slots, vcnt );
}


// the buffer is large enough: see reserve_buffer
static void copy_to_buffer(

    long *array,        // pointer to queue array -- not NULL
    long data_slot,     // data item index
    sq_item_s *item,    // pointer to item -- not NULL
    void *buffer        // buffer -- not NULL

)   {

    long size = copied_size( array[ data_slot + DATA_SLOTS ] );
    memcpy( buffer, &array[ data_slot + 1 ], size );
    item->buffer = buffer;
    item->buf_size = size;
    item->type = array[ data_slot + TYPE ];
    item->length = array[ data_slot + DATA_LENGTH ];
    item->timestamp = buffer;
    item->value = (uint8_t*) buffer + ( ( DATA_HDR - 1 ) * sizeof(long) );
    item->vcount = array[ data_slot + VEC_CNT ];
    item->vector = (sh_vec_s*) ( (uint8_t*) buffer + size );

    if ( item->vcount == 1 ) {

        item->vector[ 0 ].type = (sh_type_e) array[ data_slot + TYPE ];
        item->vector[ 0 ].len = item->length;
        item->vector[ 0 ].base = item->value;

    } else {

        initialize_item_vector( item );
    }
}


static long remove_top(

    shr_q_s *q,         // pointer to queue struct -- not NULL
    long top,           // expected slot number -- 0 if no interest
    long gen            // generation count

)   {

    view_s view = { .status = SH_OK, .extent = q->current, .slot = 0 };
    long *array = view.extent->array;
    DWORD before;
    DWORD after;

    if ( top >= HDR_END && top == array[ STACK_HEAD ] &&
         gen == array[STACK_HD_CNT] ) {

        view = insure_in_range( (shr_base_s*) q, top );
        array = view.extent->array;
        after.low = array[ top ];
        before.high = gen;
        after.high = before.high + 1;
        before.low = (ulong) top;

        if ( DWCAS( (DWORD*) &array[ STACK_HEAD ], &before, after ) ) {

            memset( (void*) &array[ top ], 0, 2 << SZ_SHIFT );
            return top;
        }
    }

    return 0;
}


#define NO_ROOM ( -1 )      // no data slot: no memory for the item


/*
    lifo_remove -- take the first item off the stack

    returns its data slot, 0 to look again, or NO_ROOM if there is no memory for
    it: it is then still there
*/
static long lifo_remove(

    shr_q_s *q,         // pointer to queue
    void **buffer,      // address of buffer pointer -- not NULL
    size_t *buff_size   // pointer to length of buffer -- not NULL

)   {

    long *array = q->current->array;
    long gen = array[ STACK_HD_CNT ];
    long top = array[ STACK_HEAD ];

    if ( top == 0 ) {

        return 0;   // stack emptied by another remove, try again

    }

    /*
     * gen and top are independent loads. On ARM top can come from an older
     * write than gen: a node that left the stack and was reused and pushed
     * again has the same slot number. Its value and next would then be
     * read from its previous life, and the DWCAS below, which sees (top, gen)
     * as current, would return an item already removed and lose the real
     * one. ORDER_READS() makes the reads below at least as new as gen
     * (spec/queue_reuse_wm.qnt, qrw_lifo_now).
     */
    ORDER_READS();

    view_s view = insure_in_range( (shr_base_s*) q, top );
    array = view.extent->array;
    long data_slot = array[ top + VALUE_OFFSET ];

    if ( data_slot == 0 ) {

        return 0;   // try again
    }

    sh_status_e status = reserve_buffer( q, data_slot, STACK_HEAD, top, gen,
                                         buffer, buff_size );

    if ( status != SH_OK ) {

        return ( status == SH_RETRY ) ? 0 : NO_ROOM;
    }

    if ( remove_top( q, top, gen ) == 0) {

        return 0;   // try again
    }

    // free queue node
    add_end( (shr_base_s*) q, top, FREE_TAIL );
    return data_slot;
}


/*
    fifo_remove -- take the first item off the item queue

    returns its data slot, 0 to look again, or NO_ROOM if there is no memory for
    it: it is then still there
*/
static long fifo_remove(

    shr_q_s *q,         // pointer to queue
    void **buffer,      // address of buffer pointer -- not NULL
    size_t *buff_size   // pointer to length of buffer -- not NULL

)   {

    long *array = q->current->array;
    long gen = array[ HEAD_CNT ];
    long head = array[ HEAD ];
    ORDER_READS();      // as in lifo_remove: next_item must not read a reused
                        // head's previous life (qrw_fifo_now); the fence in
                        // remove_front comes after the item has been read

    if ( head == array[ TAIL ] ) {

        return 0;   // try again
    }

    view_s view = insure_in_range( (shr_base_s*) q, head );
    array = view.extent->array;
    long data_slot = next_item( q, head );

    if ( data_slot == 0 ) {

        return 0;   // try again
    }

    sh_status_e status = reserve_buffer( q, data_slot, HEAD, head, gen,
                                         buffer, buff_size );

    if ( status != SH_OK ) {

        return ( status == SH_RETRY ) ? 0 : NO_ROOM;
    }

    if ( remove_front( (shr_base_s*) q, head, gen, HEAD, TAIL ) == 0 ) {

        return 0;   // try again
    }

    // free queue node
    add_end( (shr_base_s*) q, head, FREE_TAIL );
    return data_slot;
}


static bool safely_copy_data(

    shr_q_s *q,         // pointer to queue
    long data_slot,     // array index of data
    sq_item_s *item,    // item pointer
    void *buffer        // buffer -- not NULL

)   {

    // insure data is accessible
    view_s view = insure_in_range( (shr_base_s*) q, data_slot );
    if ( view.slot == 0 ) {

        return false;
    }

    long *array = view.extent->array;
    long end_slot = data_slot + array[ data_slot + DATA_SLOTS ] - 1;
    view = insure_in_range( (shr_base_s*) q, end_slot );

    if ( view.slot == 0 ) {

        return false;
    }

    array = view.extent->array;

    copy_to_buffer( array, data_slot, item, buffer );
    return true;
}


static void post_process_deq(

    shr_q_s *q,         // pointer to queue
    long data_slot,     // array index of data
    sq_item_s *item     // item pointer

)   {

    view_s view = { .extent = q->current };
    long *array = view.extent->array;
    long count = queue_depth( q );   // without the item

    if ( is_codel_active( array ) && count == 0 ) {

        clear_empty_timestamp( array );
    }

    bool expired = is_discard_on_expire( array ) &&
                   item_exceeds_delay( q, data_slot, array );
    bool need_signal = false;

    if ( count == 0 ) {

        need_signal |= add_event( q, SQ_EVNT_EMPTY );
    }

    if ( expired ) {

        need_signal |= add_event( q, SQ_EVNT_TIME );
    }

    if ( expired && is_discard_on_expire( array ) ) {

        memset( item, 0, sizeof(sq_item_s) );
        free_data_slots( (shr_base_s*) q, data_slot );
        item->status = SH_ERR_EXIST;

    } else {

        item->status = free_data_slots( (shr_base_s*) q, data_slot );
    }

    if ( need_signal && is_monitored( array ) ) {

        signal_event( q );
    }
}


/*
    confirmed_empty -- recheck an apparently empty queue with ordered reads

    The fast check in deq() reads HEAD and TAIL with two plain loads, which
    on a weakly ordered CPU (ARM) may be of different ages. Here each read is
    at least as new as the one before, a TAIL that a dead writer left one node
    behind is moved on, and HEAD_CNT and STACK_HD_CNT must not have changed at
    the end.

    returns true if queue is empty, otherwise, false
*/
static bool confirmed_empty(

    shr_q_s *q      // pointer to queue

)   {

    long *array = q->current->array;
    ORDER_READS();      // N3, after the remove this process made last
    long stack_cnt = ALOAD( &array[ STACK_HD_CNT ] );

    if ( ALOAD( &array[ STACK_HEAD ] ) != 0 ) {

        return false;

    }

    long gen = ALOAD( &array[ HEAD_CNT ] );
    long head = ALOAD( &array[ HEAD ] );
    ORDER_READS();

    return list_is_empty( q, HEAD, TAIL, head, gen ) &&
           ALOAD( &array[ STACK_HD_CNT ] ) == stack_cnt;
}


static sq_item_s deq(

    shr_q_s *q,         // pointer to queue
    void **buffer,      // address of buffer pointer, or NULL
    size_t *buff_size   // pointer to length of buffer if buffer present

)   {

    view_s view = { .extent = q->current };
    long *array = view.extent->array;
    sq_item_s item = { .status = SH_ERR_EMPTY };
    long data_slot = 0;
    bool given = ( *buffer != NULL );
    size_t size = *buff_size;

    while ( data_slot == 0 ) {

        // ordered, so that it is read again each time: lifo_remove can come back
        // without a barrier, and a plain load may then be done only once
        if ( ALOAD( &array[ STACK_HEAD ] ) == 0 ) {

            long head = array[ HEAD ];
            if (head == array[ TAIL ] ) {

                if ( !confirmed_empty( q ) ) {

                    continue;   // stale read, try again

                }

                if ( !given && *buffer != NULL ) {

                    // made for an item that another remove then took
                    free( *buffer );
                    *buffer = NULL;
                    *buff_size = size;
                }

                release_prev_extents( (shr_base_s*) q );
                return item;    // queue empty
            }

            data_slot = fifo_remove( q, buffer, buff_size );

        } else {

            data_slot = lifo_remove( q, buffer, buff_size );
        }
    }

    if ( data_slot == NO_ROOM ) {

        item.status = SH_ERR_NOMEM;

    } else if ( safely_copy_data( q, data_slot, &item, *buffer ) ) {

        post_process_deq( q, data_slot, &item );
    }

    release_prev_extents( (shr_base_s*) q );
    return item;
}


#define EVNT_GONE ( -1 )        // no event: the node was taken by another


static long next_event(

    shr_q_s *q,          // pointer to queue
    long slot

)   {

    view_s view = insure_in_range( (shr_base_s*) q, slot );
    if ( view.slot == 0 ) {

        return SQ_EVNT_NONE;
    }

    long *array = view.extent->array;
    long next = ALOAD( &array[ slot ] );

    if ( next < HDR_END ) {

        // another has taken the event and cleared its node
        return EVNT_GONE;
    }

    view = insure_in_range( (shr_base_s*) q, next );
    if ( view.slot == 0 ) {

        return SQ_EVNT_NONE;
    }

    array = view.extent->array;
    return array [ next + EVENT_OFFSET ];
}


/*
    take_event -- remove the first event of the event queue

    As for items, the list and not EVNT_SEM says whether there is one (C3).

    returns the event, or SQ_EVNT_NONE if there is none
*/
static sq_event_e take_event(

    shr_q_s *q          // pointer to queue

)   {

    while ( true ) {

        long *array = q->current->array;
        long gen = ALOAD( &array[ EVENT_HD_CNT ] );
        long head = ALOAD( &array[ EVENT_HEAD ] );
        ORDER_READS();      // as in fifo_remove

        if ( head == ALOAD( &array[ EVENT_TAIL ] ) ) {

            if ( list_is_empty( q, EVENT_HEAD, EVENT_TAIL, head, gen ) ) {

                return SQ_EVNT_NONE;
            }

            continue;
        }

        long event = next_event( q, head );

        if ( event == EVNT_GONE ) {

            continue;
        }

        if ( remove_front( (shr_base_s*) q, head, gen, EVENT_HEAD,
                           EVENT_TAIL ) != 0 ) {

            // free queue node
            add_end( (shr_base_s*) q, head, FREE_TAIL );
            return event;
        }
    }
}


static void check_for_level_event(

    shr_q_s *q          // pointer to queue

)   {

    view_s view = { .extent = q->current };
    long *array = view.extent->array;

    long level = array[ LEVEL ];
    if ( level <= 0 ) {

        return;
    }

    if ( event_disabled( array, SQ_EVNT_LEVEL ) ) {

        return;
    }

    if ( queue_depth( q ) >= level && add_event( q, SQ_EVNT_LEVEL ) ) {

        signal_event( q );
    }

    return;
}


static sh_status_e initialize_q_struct(

    shr_q_s **q,            // address of q struct pointer -- not NULL
    sq_mode_e mode          // read/write mode

) {

    *q = calloc( 1, sizeof(shr_q_s) );
    if ( *q == NULL ) {

        return SH_ERR_NOMEM;
    }

    (*q)->current = calloc( 1, sizeof(extent_s) );
    if ( (*q)->current == NULL ) {

        free( *q );
        *q = NULL;
        return SH_ERR_NOMEM;
    }

    (*q)->prev = (*q)->current;
    (*q)->mode = mode;

    return SH_OK;
}



static bool is_valid_queue(

    shr_q_s *q          // pointer to queue

)   {

    long *array = q->current->array;

    if ( memcmp( &array[ OBJ ], SHRQ, sizeof(SHRQ) - 1 ) != 0 ) {

        return false;
    }

    if ( array[ VERSION ] != QVERSION ) {

        return false;
    }

    return true;
}


static sh_status_e release_semaphores(

    shr_q_s **q         // address of q struct pointer -- not NULL

)   {

    int rc = sem_destroy( (sem_t*) &(*q)->current->array[ DEQ_SEM ] );
    if ( rc < 0 ) {

        return SH_ERR_SYS;
    }

    rc = sem_destroy( (sem_t*) &(*q)->current->array[ ENQ_SEM ] );
    if ( rc < 0 ) {

        return SH_ERR_SYS;
    }

    rc = sem_destroy( (sem_t*) &(*q)->current->array[ EVNT_SEM ] );
    if ( rc < 0 ) {

        return SH_ERR_SYS;
    }

    return SH_OK;
}


/*
    take_token -- take a token if there is one (C4)
*/
static sh_status_e take_token(

    long *sem           // semaphore

)   {

    while ( sem_trywait( (sem_t*) sem ) < 0 ) {

        if ( errno == EAGAIN ) {

            return SH_ERR_EMPTY;
        }

        if ( errno == EINVAL ) {

            return SH_ERR_STATE;
        }
    }

    return SH_OK;
}


/*
    sleep_on -- sleep until there is a token, and take it, but no longer than
    RECHECK_SEC (C5) or until deadline

    returns SH_OK to look again, SH_ERR_EMPTY once deadline has passed
*/
static sh_status_e sleep_on(

    long *sem,                  // semaphore
    struct timespec *deadline   // absolute time, or NULL for none

)   {

    struct timespec until;
    clock_gettime( CLOCK_REALTIME, &until );
    until.tv_sec += RECHECK_SEC;
    bool last = false;

    if ( deadline != NULL && timespeccmp( deadline, &until, < ) ) {

        until = *deadline;
        last = true;
    }

    while ( sem_timedwait( (sem_t*) sem, &until ) < 0 ) {

        if ( errno == ETIMEDOUT ) {

            return last ? SH_ERR_EMPTY : SH_OK;
        }

        if ( errno == EINVAL ) {

            return SH_ERR_STATE;
        }
    }

    return SH_OK;
}


static sh_status_e deq_release_gate(

    shr_q_s *q          // pointer to queue

)   {

    long *array = q->current->array;

    while ( sem_post( (sem_t*) &array[ DEQ_SEM ] ) < 0 ) {

        if ( errno == EINVAL ) {

            return SH_ERR_STATE;
        }

        if ( errno == EOVERFLOW ) {

            break;  // plenty
        }
    }

    return SH_OK;
}


static sh_status_e enq_release_gate(

    shr_q_s *q          // pointer to queue

)   {

    long *array = q->current->array;

    while ( sem_post( (sem_t*) &array[ ENQ_SEM ] ) < 0 ) {

        if ( errno == EINVAL ) {

            return SH_ERR_STATE;
        }

        if ( errno == EOVERFLOW ) {

            break;  // plenty
        }
    }

    return SH_OK;
}


/*
    read the header of the first item of a list: the item queue (first is
    HEAD, the dummy node before the first item) or the adaptive LIFO stack
    (first is STACK_HEAD, the node holding the top item)

    A remove takes the item with a DWCAS on ( first, counter ) and frees its
    node and data slot only after that, and the counter changes on every
    DWCAS. So if first and counter are unchanged after the header has been
    read, the item was still in the list, its data slot not freed, and the
    header is its own. The ORDER_READS() before the re-read is needed on ARM:
    a header read from a reused data slot was written after the remove's
    DWCAS, and once that write has been read the re-read must see the DWCAS
    (spec/queue_head_wm.qnt, qhw_reuse_no_fence).

    returns 1 with the header read, 0 if the list is empty, -1 if the list
    changed while it was read (try again)
*/
static int read_first_item(

    shr_q_s *q,                 // pointer to queue -- not NULL
    long first,                 // HEAD or STACK_HEAD
    long counter,               // HEAD_CNT or STACK_HD_CNT
    bool stack,                 // first names the item's node, not the one before
    struct timespec *added,     // out: time the item was added
    long *id                    // out: unique id of the item

)   {

    long *array = q->current->array;
    long gen = ALOAD( &array[ counter ] );
    long top = ALOAD( &array[ first ] );
    ORDER_READS();      // as in fifo_remove and lifo_remove
    long node = top;

    if ( stack ) {

        if ( top == 0 ) {

            return 0;
        }

    } else {

        if ( top == ALOAD( &array[ TAIL ] ) ) {

            return list_is_empty( q, first, TAIL, top, gen ) ? 0 : -1;
        }

        // the node after the dummy holds the first item
        view_s view = insure_in_range( (shr_base_s*) q, top );

        if ( view.slot == 0 ) {

            return -1;
        }

        node = ALOAD( &view.extent->array[ top ] );

        if ( node < HDR_END || node == top ) {

            return -1;
        }
    }

    view_s view = insure_in_range( (shr_base_s*) q, node + VALUE_OFFSET );

    if ( view.slot == 0 ) {

        return -1;
    }

    long data_slot = ALOAD( &view.extent->array[ node + VALUE_OFFSET ] );

    if ( data_slot < HDR_END ) {

        return -1;
    }

    view = insure_in_range( (shr_base_s*) q, data_slot + DATA_HDR - 1 );

    if ( view.slot == 0 ) {

        return -1;
    }

    long *data = view.extent->array;
    struct timespec ts = {
        .tv_sec = ALOAD( &data[ data_slot + TM_SEC ] ),
        .tv_nsec = ALOAD( &data[ data_slot + TM_NSEC ] )
    };
    long uid = ALOAD( &data[ data_slot + UID ] );

    ORDER_READS();

    if ( ALOAD( &array[ counter ] ) != gen || ALOAD( &array[ first ] ) != top ) {

        return -1;
    }

    *added = ts;
    *id = uid;
    return 1;
}


static inline void guard_q_memory(

    shr_q_s *q          // pointer to queue

)   {

    (void) AFA( &q->accessors, 1 );

    /*
     * A full fence, not just the acquire of the AFA: release_prev_extents
     * reads accessors after reading base->current, and this call reads
     * base->current after raising accessors. On ARM, without it, each side
     * can see the other's old value and the releaser unmaps the extent this
     * call is about to use (spec/extent_wm.qnt, ewm_2thread_small_rel_only).
     */
    ORDER_READS();
}


static inline void unguard_q_memory(

    shr_q_s *q          // pointer to queue

)   {

    (void) AFS( &q->accessors, 1 );
}


/*
    add_item -- body of every add: value, or vector if not NULL
*/
static sh_status_e add_item(

    shr_q_s *q,                 // pointer to queue -- not NULL
    void *value,                // item, if no vector
    size_t length,              // length of item
    sh_vec_s *vector,           // vector, or NULL
    int vcnt,                   // count of vector
    sh_type_e type,             // type of vector
    bool wait,                  // sleep while full
    struct timespec *timeout    // for no longer than this, or NULL

)   {

    struct timespec deadline;

    if ( timeout != NULL ) {

        clock_gettime( CLOCK_REALTIME, &deadline );
        timespecadd( &deadline, timeout, &deadline );
    }

    guard_q_memory( q );

    long prev_count = 0;
    sh_status_e status = take_token( &q->current->array[ ENQ_SEM ] );
    bool expired = false;

    while ( status != SH_ERR_STATE ) {

        if ( queue_depth( q ) >= q->current->array[ MAX_DEPTH ] ) {

            status = SH_ERR_LIMIT;

        } else if ( vector != NULL ) {

            status = ( vcnt == 1 ) ?
                enq( q, vector[ 0 ].base, vector[ 0 ].len, vector[ 0 ].type,
                     &prev_count ) :
                enqv( q, vector, vcnt, type, &prev_count );

        } else {

            status = enq( q, value, length, SH_OBJ_T, &prev_count );
        }

        if ( status != SH_ERR_LIMIT || !wait || expired ) {

            break;
        }

        status = sleep_on( &q->current->array[ ENQ_SEM ],
                           timeout ? &deadline : NULL );
        expired = ( status == SH_ERR_EMPTY );   // one last look
    }

    if ( status == SH_OK ) {

        status = deq_release_gate( q );

        if ( status == SH_OK ) {

            signal_arrival( q, prev_count );
            check_for_level_event( q );
        }

    } else if ( status != SH_ERR_LIMIT && status != SH_ERR_STATE ) {

        enq_release_gate( q );  // the room is still there for another
    }

    unguard_q_memory( q );
    return status;
}


/*
    remove_item -- body of every remove

    A remove that waits stops waiting when shr_q_prod is called during it: when
    PRODS is no longer what it was at the start (rules P1-P3 in
    spec/queue_prod.qnt). PRODS never goes down, so its value alone says nothing.
    It is read before the call is counted in CALL_BLOCKS, so that a prod by
    whoever found this call in shr_q_call_count is never missed.
*/
static sq_item_s remove_item(

    shr_q_s *q,                 // pointer to queue -- not NULL
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size,          // pointer to size of buffer -- not NULL
    bool wait,                  // sleep while empty
    struct timespec *timeout    // for no longer than this, or NULL

)   {

    struct timespec deadline;

    if ( timeout != NULL ) {

        clock_gettime( CLOCK_REALTIME, &deadline );
        timespecadd( &deadline, timeout, &deadline );
    }

    guard_q_memory( q );
    long prods = ALOAD( &q->current->array[ PRODS ] );

    if ( wait ) {

        (void) AFA( &q->current->array[ CALL_BLOCKS ], 1 );

        if ( is_call_monitored( q->current->array ) ) {

            signal_call( q );
        }
    }

    sq_item_s item = { 0 };
    bool expired = false;
    sh_status_e status = take_token( &q->current->array[ DEQ_SEM ] );

    while ( status != SH_ERR_STATE ) {

        item = deq( q, buffer, buff_size );

        if ( item.status == SH_OK ) {

            item.status = enq_release_gate( q );
            break;
        }

        if ( item.status == SH_ERR_EXIST ) {    // expired and discarded

            enq_release_gate( q );
            status = take_token( &q->current->array[ DEQ_SEM ] );
            continue;
        }

        if ( item.status == SH_ERR_NOMEM && status == SH_OK ) {

            deq_release_gate( q );  // the item is still there for another
        }

        if ( item.status != SH_ERR_EMPTY || expired ) {

            break;
        }

        if ( !wait ) {

            if ( is_call_monitored( q->current->array ) ) {

                signal_call( q );
            }

            break;
        }

        if ( ALOAD( &q->current->array[ PRODS ] ) != prods ) {

            deq_release_gate( q );  // release the next one too
            break;
        }

        status = sleep_on( &q->current->array[ DEQ_SEM ],
                           timeout ? &deadline : NULL );
        expired = ( status == SH_ERR_EMPTY );   // one last look
    }

    if ( status == SH_ERR_STATE ) {

        item = (sq_item_s) { .status = SH_ERR_STATE };
    }

    if ( wait ) {

        (void) AFA( &q->current->array[ CALL_UNBLOCKS ], 1 );
    }

    unguard_q_memory( q );
    return item;
}


/*
================================================================================

    public function interface

================================================================================
*/


/*
    shr_q_create -- create shared memory queue using name

    Creates shared queue using name to mmap POSIX shared memory object.

    The max depth argument specifies the maximum number of items allowed on
    queue.  When max depth is reached a depth event is generated and no more
    items can be added to queue.  A value of 0 defaults to max possible value.

    The mode specifies the ability to add items to or remove items from the
    queue.  The default of 0 indicates that queue instance is unable to make
    changes to the shared queue.

    The returned queue will be opened for updates unless the mode specifies it
    as immutable.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if pointer to queue struct is NULL, max_depth is less than
                    zero, or if no queue name
    SH_ERR_ACCESS   on permissions error for queue name
    SH_ERR_EXIST    if queue already exists
    SH_ERR_NOMEM    if not enough memory to allocate
    SH_ERR_PATH     if error in queue name
    SH_ERR_SYS      if system call returns an error
*/
extern sh_status_e shr_q_create(

    shr_q_s **q,            // address of q struct pointer -- not NULL
    char const * const name,// name of q as a null terminated string -- not NULL
    unsigned int max_depth, // max depth allowed at which add of item is blocked
    sq_mode_e mode          // read/write mode

)   {

    if ( q == NULL || name == NULL || max_depth > SEM_VALUE_MAX ) {

        return SH_ERR_ARG;
    }

    sh_status_e status = perform_name_validations( name, NULL );
    if ( status == SH_ERR_STATE ) {

        return SH_ERR_EXIST;
    }

    if ( status != SH_ERR_EXIST ) {

        return status;
    }

    status = create_hidden_object( (shr_base_s**) q, sizeof(shr_q_s), name, QVERSION );
    if ( status ) {

        return status;
    }

    status = format_as_queue( *q, max_depth, mode );
    if ( status == SH_OK ) {

        // only a complete queue can be opened
        status = publish_object( (shr_base_s*) *q, name, SHRQ, sizeof(SHRQ) - 1 );
    }

    if ( status ) {

        discard_object( (shr_base_s**) q );
    }

    return status;
}


/*
    shr_q_open -- open shared memory queue for modification using name

    Opens shared queue using name to mmap shared memory.  Queue must already
    exist before it is opened.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if pointer to queue struct or name is not NULL
	SH_ERR_NOMEM	failed memory allocation
    SH_ERR_ACCESS   on permissions error for queue name
    SH_ERR_EXIST    if queue does not already exist
    SH_ERR_PATH     if error in queue name
    SH_ERR_STATE    if incompatible implementation
    SH_ERR_SYS      if system call returns an error
*/
extern sh_status_e shr_q_open(

    shr_q_s **q,            // address of q struct pointer -- not NULL
    char const * const name,// name of q as a null terminated string -- not NULL
    sq_mode_e mode          // read/write mode

)   {

    if ( q == NULL || name == NULL ) {

        return SH_ERR_ARG;
    }


    size_t size = 0;
    sh_status_e status = perform_name_validations( name, &size );
    if ( status ) {

        return status;
    }

    status = initialize_q_struct( q, mode );
    if ( status ) {

        return status;
    }

    status = map_shared_memory( (shr_base_s**) q, name, size );
    if ( status ) {

        return status;
    }

    if ( is_valid_queue( *q ) ) {

        return SH_OK;
    }

    shr_q_close( q );
    return SH_ERR_STATE;
}


/*
    shr_q_close -- close shared memory queue

    Closes shared queue and releases associated memory.  The pointer to the
    queue instance will be NULL on return.  If threads share the handle, call
    it only after every other thread has finished with it.

    returns sh_status_e:

    SH_OK       on success
    SH_ERR_ARG  if pointer to queue struct is NULL
*/
extern sh_status_e shr_q_close(

    shr_q_s **q         // address of q struct pointer -- not NULL

)   {

    if ( q == NULL || *q == NULL ) {

        return SH_ERR_ARG;
    }

    close_base( (shr_base_s*) *q );

    free( *q );
    *q = NULL;

    return SH_OK;
}


/*
    shr_q_destroy -- unlink and release shared memory queue

    Unlink shared queue and releases associated memory and resources.  The
    pointer to the queue instance will be NULL on return. Shared queue will not
    be available or usable to other processes.
    If threads share the handle, call it only after every other thread has
    finished with it.

    returns sh_status_e:

    SH_OK       on success
    SH_ERR_ARG  if pointer to queue struct is NULL
    SH_ERR_SYS  if an error occurs releasing associated resources
*/
extern sh_status_e shr_q_destroy(

    shr_q_s **q         // address of q struct pointer -- not NULL

)   {

    if ( q == NULL || *q == NULL ) {

        return SH_ERR_ARG;
    }

    release_prev_extents( (shr_base_s*) *q );

    sh_status_e status = release_semaphores( q );
    if ( status ) {

        free( *q );
        *q = NULL;
        return status;
    }

    status = release_mapped_memory( (shr_base_s**) q );

    free( *q );
    *q = NULL;

    return status;
}


/*
    shr_q_monitor -- registers calling process for notification using signals
                     when events occur on shared queue

    Any non-zero signal value registers calling process for notification using
    the specified signal when an queue event occurs.  A signal value of zero
    unregisters the process if it is currently registered.  Only a single
    process can be registered for event notifications.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if pointer to queue struct is NULL, or if signal not greater
                    than or equal to zero, or signal not in valid range
    SH_ERR_STATE    if unable to add pid
*/
extern sh_status_e shr_q_monitor(

    shr_q_s *q,         // pointer to queue struct
    int signal          // signal to use for event notification

)   {

    if ( q == NULL || signal < 0 ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    long *array = q->current->array;
    long pid = getpid();
    long prev = array[ NOTIFY_PID ];

    if ( signal == 0 ) {

        pid = 0;
    }

    if ( CAS( &array[ NOTIFY_PID ], &prev, pid ) ) {

        array[ NOTIFY_SIGNAL ] = signal;
        unguard_q_memory( q );
        return SH_OK;
    }

    unguard_q_memory( q );
    return SH_ERR_STATE;
}


/*
    shr_q_listen -- registers calling process for notification when items
                    arrive on shared queue

    Any non-zero value registers calling process for notification  using the
    specified signal when an item arrives on queue.  A value of zero unregisters
    the process if it is currently registered.  Only a single process can be
    registered for event notifications.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if pointer to queue struct is NULL, or if signal not greater
                    than or equal to zero, or signal not in valid range
    SH_ERR_STATE    if unable to add pid, or unregistering and pid does not match
*/
extern sh_status_e shr_q_listen(

    shr_q_s *q,         // pointer to queue struct
    int signal          // signal to use for item arrival notification

)   {

    if ( q == NULL || signal < 0 ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    long *array = q->current->array;
    long pid = getpid();
    long prev = array[ LISTEN_PID ];

    if ( signal == 0 ) {

        pid = 0;
    }

    if ( CAS( &array[ LISTEN_PID ], &prev, pid ) ) {

        array[ LISTEN_SIGNAL ] = signal;
        unguard_q_memory( q );
        return SH_OK;
    }

    unguard_q_memory( q );
    return SH_ERR_STATE;
}


/*
    shr_q_call -- registers calling process for notification when queue removes
                  will block because queue is empty

    Any non-zero value registers calling process for notification  using the
    specified signal when a call blocks on remove from queue.  A value of zero
    unregisters the process if it is currently registered.  Only a single
    process can be registered for event notifications.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if pointer to queue struct is NULL, or if signal not greater
                    than or equal to zero, or signal not in valid range
    SH_ERR_STATE    if unable to add pid, or unregistering and pid does not match
*/
extern sh_status_e shr_q_call(

    shr_q_s *q,         // pointer to queue struct
    int signal          // signal to use for queue empty notification

)   {

    if ( q == NULL || signal < 0 ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    long *array = q->current->array;
    long pid = getpid();
    long prev = array[ CALL_PID ];

    if ( signal == 0 ) {

        pid = 0;
    }

    if ( CAS( &array[ CALL_PID ], &prev, pid ) ) {

        array[ CALL_SIGNAL ] = signal;
        unguard_q_memory( q );
        return SH_OK;
    }

    unguard_q_memory( q );
    return SH_ERR_STATE;
}


/*
    shr_q_add -- add item to queue

    Non-blocking add of an item to shared queue.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_LIMIT    if queue size is at maximum depth
    SH_ERR_ARG      if q is NULL, value is NULL, or length is <= 0
    SH_ERR_STATE    if q is immutable or read only or q corrupted
    SH_ERR_NOMEM    if not enough memory to satisfy request
*/
extern sh_status_e shr_q_add(

    shr_q_s *q,         // pointer to queue -- not NULL
    void *value,        // pointer to item -- not NULL
    size_t length       // length of item -- greater than 0

)   {

    if ( q == NULL || value == NULL || length <= 0 ) {

        return SH_ERR_ARG;
    }

    if ( !( q->mode & SQ_WRITE_ONLY ) ) {

        return SH_ERR_STATE;
    }

    return add_item( q, value, length, NULL, 0, SH_OBJ_T, false, NULL );
}


/*
    shr_q_add_wait -- attempt to add item to queue

    Attempt add of an item to shared queue, and block if at max depth limit
    until depth limit allows.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL, value is NULL, or length is <= 0
    SH_ERR_STATE    if q is immutable or read only or q corrupted
    SH_ERR_NOMEM    if not enough memory to satisfy request
*/
extern sh_status_e shr_q_add_wait(

    shr_q_s *q,         // pointer to queue -- not NULL
    void *value,        // pointer to item -- not NULL
    size_t length       // length of item -- greater than 0

)   {

    if ( q == NULL || value == NULL || length <= 0 ) {

        return SH_ERR_ARG;
    }

    if ( !( q->mode & SQ_WRITE_ONLY ) ) {

        return SH_ERR_STATE;
    }

    return add_item( q, value, length, NULL, 0, SH_OBJ_T, true, NULL );
}


/*
    shr_q_add_timedwait -- attempt to add item to queue

    Attempt add of an item to shared queue, and block if at max depth limit
    until depth limit allows or timeout value reached.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_LIMIT    if queue size is at maximum depth
    SH_ERR_ARG      if q is NULL, value is NULL, length is <= 0, or timeout
                    is NULL
    SH_ERR_STATE    if q is immutable or read only or q corrupted
    SH_ERR_NOMEM    if not enough memory to satisfy request
*/
extern sh_status_e shr_q_add_timedwait(

    shr_q_s *q,                 // pointer to queue -- not NULL
    void *value,                // pointer to item -- not NULL
    size_t length,              // length of item -- greater than 0
    struct timespec *timeout    // timeout value -- not NULL

)   {

    if ( q == NULL || value == NULL || length <= 0 || timeout == NULL ) {

        return SH_ERR_ARG;
    }

    if ( !( q->mode & SQ_WRITE_ONLY ) ) {

        return SH_ERR_STATE;
    }

    return add_item( q, value, length, NULL, 0, SH_OBJ_T, true, timeout );
}


/*
    shr_q_addv -- add vector of items to queue

    Non-blocking add of a vector of items to shared queue.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_LIMIT    if queue size is at maximum depth
    SH_ERR_ARG      if q is NULL, vector is NULL, or vcnt is < 1
    SH_ERR_STATE    if q is immutable or read only
    SH_ERR_NOMEM    if not enough memory to satisfy request
*/
extern sh_status_e shr_q_addv(

    shr_q_s *q,         // pointer to queue struct -- not NULL
    sh_vec_s *vector,   // pointer to vector of items -- not NULL
    int vcnt,           // count of vector array -- must be >= 1
    sh_type_e repr      // type represented by vector

)   {

    if ( q == NULL || vector == NULL || vcnt < 1 ) {

        return SH_ERR_ARG;
    }

    if ( !( q->mode & SQ_WRITE_ONLY ) ) {

        return SH_ERR_STATE;
    }

    return add_item( q, NULL, 0, vector, vcnt, repr, false, NULL );
}


/*
    shr_q_addv_wait -- attempt to add vector of items to queue

    Attempt to add a vector of items to shared queue, and block if at max depth
    limit until depth limit allows.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL, vector is NULL, or vcnt is < 1
    SH_ERR_NOMEM    if not enough memory to satisfy request
*/
extern sh_status_e shr_q_addv_wait(

    shr_q_s *q,         // pointer to queue struct -- not NULL
    sh_vec_s *vector,   // pointer to vector of items -- not NULL
    int vcnt,           // count of vector array -- must be >= 1
    sh_type_e repr      // type represented by vector

)   {

    if ( q == NULL || vector == NULL || vcnt < 1 ) {

        return SH_ERR_ARG;
    }

    if ( !( q->mode & SQ_WRITE_ONLY ) ) {

        return SH_ERR_STATE;
    }

    return add_item( q, NULL, 0, vector, vcnt, repr, true, NULL );
}


/*
    shr_q_addv_timedwait -- attempt to add vector of items to queue for
                            specified period

    Attempt to add a vector of items to shared queue, and block if at max depth
    limit until depth limit allows or timeout value reached.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_LIMIT    if queue size is at maximum depth
    SH_ERR_ARG      if q is NULL, vector is NULL, vcnt is < 1, or timeout
                    is NULL
    SH_ERR_STATE    if q is immutable or read only or q corrupted
    SH_ERR_NOMEM    if not enough memory to satisfy request
*/
extern sh_status_e shr_q_addv_timedwait(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    sh_vec_s *vector,           // pointer to vector of items -- not NULL
    int vcnt,                   // count of vector array -- must be >= 1
    sh_type_e repr,             // type represented by vector
    struct timespec *timeout    // timeout value -- not NULL

)   {

    if ( q == NULL || vector == NULL || vcnt < 1 || timeout == NULL ) {

        return SH_ERR_ARG;
    }

    if ( !( q->mode & SQ_WRITE_ONLY ) ) {

        return SH_ERR_STATE;
    }

    return add_item( q, NULL, 0, vector, vcnt, repr, true, timeout );
}


/*
    shr_q_remove -- remove item from queue

    Non-blocking remove of an item from shared queue.  If buffer is provided, it
    will be validated as being large enough using the specified size, and will
    contain the data upon return.  If buffer is not large enough, the memory
    will be released using free and allocated with malloc to be the correct size
    to hold the queued item data.  Upon resizing of buffer, the length will be
    large enough to contain the returned data.  If buffer is not provided, a
    buffer will be allocated that is at least large enough to contain the item
    being removed and the length of buffer will be updated.

    A struct of type sq_item_s is returned in all cases, with the status of the
    call, a pointer to the data value being returned in the buffer, the length
    of the data being returned, and a pointer to timestamp in the buffer of when
    the item was added to the queue.

    returned sh_status_e:

    SH_OK           on success
    SH_ERR_EMPTY    if q is empty
    SH_ERR_ARG      if q is NULL, or buffer pointer not NULL and length <= 0
    SH_ERR_STATE    if q is immutable or write only
    SH_ERR_NOMEM    if not enough memory to satisfy request; the item is left
                    on the queue
*/
extern sq_item_s shr_q_remove(

    shr_q_s *q,         // pointer to queue structure -- not NULL
    void **buffer,      // address of buffer pointer -- not NULL
    size_t *buff_size   // pointer to size of buffer -- not NULL

)   {

    if ( q == NULL ||
         buffer == NULL ||
         buff_size == NULL ||
         ( *buffer != NULL && *buff_size <= 0 ) ) {

        return (sq_item_s) { .status = SH_ERR_ARG };
    }

    if ( !( q->mode & SQ_READ_ONLY ) ) {

        return (sq_item_s) { .status = SH_ERR_STATE };
    }

    return remove_item( q, buffer, buff_size, false, NULL );
}


/*
    shr_q_remove_wait -- attempt to remove item from queue, block if empty

    Remove an item from shared queue and block if queue is empty.  If
    buffer is provided, it will be validated as being large enough using
    the specified size, and will contain the data upon return.  If buffer is not
    large enough, the memory will be released using free and allocated with
    malloc to be the correct size to hold the queued item data.  Upon resizing
    of buffer, the length will large enough to contain the returned data.  If
    buffer is not provided, a buffer will be allocated that is large enough to
    contain the data being removed and the length of buffer will be updated.

    A struct of type sq_item_s is returned in all cases, with the status of the
    call, a pointer to the data value being returned in the buffer, the length
    of the data being returned, and a pointer to timestamp in the buffer of when
    the item was added to the queue.

    returned sh_status_e:

    SH_OK           on success
    SH_ERR_EMPTY    if q is empty
    SH_ERR_ARG      if q is NULL, or buffer pointer not NULL and length <= 0
    SH_ERR_STATE    if q is immutable or write only
    SH_ERR_NOMEM    if not enough memory to satisfy request; the item is left
                    on the queue
*/
extern sq_item_s shr_q_remove_wait(

    shr_q_s *q,             // pointer to queue struct -- not NULL
    void **buffer,          // address of buffer pointer -- not NULL

    size_t *buff_size       // pointer to size of buffer -- not NULL

)   {

    if ( q == NULL ||
         buffer == NULL ||
         buff_size == NULL ||
         ( *buffer != NULL && *buff_size <= 0 ) ) {

        return (sq_item_s) { .status = SH_ERR_ARG };
    }

    if ( !( q->mode & SQ_READ_ONLY ) ) {

        return (sq_item_s) { .status = SH_ERR_STATE };
    }

    return remove_item( q, buffer, buff_size, true, NULL );
}


/*
    shr_q_remove_timedwait -- attempt to remove item from queue for specified
    amount of time

    Remove an item from shared queue that blocks if queue is empty, but only
    for time period specfied by timeout value.  If buffer is provided, it will
    be validated as being large enough using the specified size, and will
    contain the data upon return.  If buffer is not large enough, the memory
    will be released using free and allocated with malloc to be the correct size
    to hold the queued item data.  Upon resizing of buffer, the length will
    large enough to contain the returned data.  If buffer is not provided, a
    buffer will be allocated that is large enough to contain the data being
    removed and the length of buffer will be updated.

    A struct of type sq_item_s is returned in all cases, with the status of the
    call, a pointer to the data value being returned in the buffer, the length
    of the data being returned, and a pointer to timestamp in the buffer of when
    the item was added to the queue.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_EMPTY    if q is empty
    SH_ERR_ARG      if q is NULL, or buffer pointer not NULL and length <= 0
    SH_ERR_STATE    if q is immutable or write only
    SH_ERR_NOMEM    if not enough memory to satisfy request; the item is left
                    on the queue
*/
extern sq_item_s shr_q_remove_timedwait(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size,          // pointer to size of buffer -- not NULL
    struct timespec *timeout    // timeout value -- not NULL

)   {

    if ( q == NULL ||
         buffer == NULL ||
         buff_size == NULL ||
         ( *buffer != NULL && *buff_size <= 0 ) ||
         timeout == NULL ) {

        return (sq_item_s) { .status = SH_ERR_ARG };
    }

    if ( !( q->mode & SQ_READ_ONLY ) ) {

        return (sq_item_s) { .status = SH_ERR_STATE };
    }

    return remove_item( q, buffer, buff_size, true, timeout );
}


/*
    shr_q_event -- returns active event or SQ_EVNT_NONE when either empty or
    error condition

*/
extern sq_event_e shr_q_event(

    shr_q_s *q                  // pointer to queue struct -- not NULL

)   {

    if ( q == NULL ) {

        return SQ_EVNT_NONE;
    }

    guard_q_memory( q );

    (void) take_token( &q->current->array[ EVNT_SEM ] );
    sq_event_e event = take_event( q );

    release_prev_extents( (shr_base_s*) q );

    unguard_q_memory( q );
    return event;
}


/*
    shr_q_event_timedwait -- attempts for specified amount of time to return
    active event or SQ_EVNT_NONE when empty, timed out, or error condition

*/
extern sq_event_e shr_q_event_timedwait(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    struct timespec *timeout    // timeout value -- not NULL

)   {

    if ( q == NULL ) {

        return SQ_EVNT_NONE;
    }

    struct timespec deadline;
    clock_gettime( CLOCK_REALTIME, &deadline );
    timespecadd( &deadline, timeout, &deadline );

    guard_q_memory( q );

    sh_status_e status = take_token( &q->current->array[ EVNT_SEM ] );
    sq_event_e event = SQ_EVNT_NONE;
    bool expired = false;

    while ( status != SH_ERR_STATE ) {

        event = take_event( q );

        if ( event != SQ_EVNT_NONE || expired ) {

            break;
        }

        status = sleep_on( &q->current->array[ EVNT_SEM ], &deadline );
        expired = ( status == SH_ERR_EMPTY );   // one last look
    }

    release_prev_extents( (shr_base_s*) q );

    unguard_q_memory( q );
    return event;
}


/*
    shr_q_explain -- return a null-terminated string explanation of status code

    returns non-NULL null-terminated string error explanation
*/
extern char *shr_q_explain(

    sh_status_e status          // status code

)   {

    return shr_explain( status );
}


/*
    shr_q_exceeds_idle_time -- tests to see if no item has been added within the
    specified time limit

    returns true if limit is equaled or exceeded, otherwise false
*/
extern bool shr_q_exceeds_idle_time(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    time_t lim_secs,            // time limit in seconds
    long lim_nsecs              // time limit in nanoseconds

)   {

    if ( q == NULL ) {

        return false;
    }

    guard_q_memory( q );

    long *array = q->current->array;
    struct timespec last;

    do {

        // both words of one add: the seconds of one and the nanoseconds of the
        // next can be a second off
        last.tv_sec = ALOAD( &array[ TS_SEC ] );
        last.tv_nsec = ALOAD( &array[ TS_NSEC ] );

    } while ( ALOAD( &array[ TS_SEC ] ) != last.tv_sec );

    unguard_q_memory( q );

    struct timespec limit = {
        .tv_sec = lim_secs + lim_nsecs / 1000000000,
        .tv_nsec = lim_nsecs % 1000000000
    };
    struct timespec curr_time;
    struct timespec idle;
    (void) clock_gettime( CLOCK_REALTIME, &curr_time );
    timespecsub( &curr_time, &last, &idle );
    return timespeccmp( &idle, &limit, >= );
}


/*
    shr_q_count -- returns count of items on queue, or -1 if it fails

*/
extern long shr_q_count(

    shr_q_s *q                  // pointer to queue struct -- not NULL

)   {

    if ( q == NULL ) {

        return -1;
    }

    guard_q_memory( q );

    long result = -1;
    result = queue_depth( q );

    unguard_q_memory( q );
    return result;
}


/*
    shr_q_buffer -- returns max size needed to read items from queue

*/
extern size_t shr_q_buffer(

    shr_q_s *q                  // pointer to queue struct -- not NULL

)   {

    if ( q == NULL ) {

        return 0;
    }

    guard_q_memory( q );

    long result = -1;
    result = q->current->array[ BUFFER ];

    unguard_q_memory( q );
    return result;
}


/*
    shr_q_level -- sets value for queue depth level event generation and for
    adaptive LIFO

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL, or level not greater than 0

*/
extern sh_status_e shr_q_level(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    int level                   // level at which to generate level event

)   {

    if ( q == NULL || level <= 0 ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    extent_s *extent = q->current;
    long *array = extent->array;
    long prev = array[ LEVEL ];

    (void) CAS( &array[ LEVEL ], &prev, level );

    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_timelimit -- sets time limit of item on queue before producing a max
    time limit event

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL

*/
extern sh_status_e shr_q_timelimit(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    time_t seconds,             // number of seconds till event
    long nanoseconds            // number of nanoseconds till event

)   {

    if ( q == NULL ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    long *array = q->current->array;
    struct timespec prev;
    DWORD next;
    next.low = seconds;
    next.high = nanoseconds;

    do {

        prev.tv_sec = array[ LIMIT_SEC ];
        prev.tv_nsec = array[ LIMIT_NSEC ];

    } while ( !DWCAS( (DWORD*) &array[ LIMIT_SEC ], (DWORD*) &prev, next ) );

    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_clean  -- remove items from front of queue that have exceeded
    specified time limit

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q or timespec is NULL
    SH_ERR_STATE    if q is immutable or write only, or not a valid queue
    SH_ERR_NOMEM    if not enough memory to satisfy request

*/
extern sh_status_e shr_q_clean(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    struct timespec *timelimit  // timelimit value -- not NULL

)   {

    if ( q == NULL || timelimit == NULL ) {

        return SH_ERR_ARG;
    }

    if ( !( q->mode & SQ_READ_ONLY ) ) {

        return SH_ERR_STATE;
    }

    sh_status_e status;
    struct timespec curr_time;
    bool token = false;

    guard_q_memory( q );

    while( true ) {

        status = take_token( &q->current->array[ DEQ_SEM ] );

        if ( status == SH_ERR_STATE ) {

            unguard_q_memory( q );
            return status;
        }

        token = ( status == SH_OK );
        long *array = q->current->array;
        long gen = array[ HEAD_CNT ];
        long head = array[ HEAD ];
        ORDER_READS();      // as in fifo_remove: there may have been no token
                            // to order these reads

        if ( head == array[ TAIL ] ) {

            if ( !list_is_empty( q, HEAD, TAIL, head, gen ) ) {

                if ( token ) {

                    deq_release_gate( q );
                }

                continue;
            }

            break;
        }

        view_s view = insure_in_range( (shr_base_s*) q, head );
        array = view.extent->array;
        long data_slot = next_item( q, head );

        if ( data_slot == 0 ) {

            break;
        }

        // insure data is accessible
        view = insure_in_range( (shr_base_s*) q, data_slot );
        if ( view.slot == 0 ) {

            break;
        }

        clock_gettime( CLOCK_REALTIME, &curr_time );

        if ( !item_exceeds_limit( q, data_slot, timelimit, &curr_time ) ) {

            break;
        }

        if ( remove_front( (shr_base_s*) q, head, gen, HEAD, TAIL ) == 0 ) {

            break;
        }

        // free queue node
        add_end( (shr_base_s*) q, head, FREE_TAIL );
        free_data_slots( (shr_base_s*) q, data_slot );

        status = enq_release_gate( q );
        if ( status ) {

            unguard_q_memory( q );
            return status;
        }
    }

    status = token ? deq_release_gate( q ) : SH_OK;
    unguard_q_memory( q );
    return status;
}


/*
shr_q_last_empty  -- returns timestamp of last time queue became non-empty

    Note:  Only updates if there is a registered monitoring process

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q or timestamp is NULL
    SH_ERR_EMPTY    if q is currently empty, timestamp not updated

*/
extern sh_status_e shr_q_last_empty(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    struct timespec *timestamp  // timestamp pointer -- not NULL

)   {

    if ( q == NULL || timestamp == NULL ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    long *array = q->current->array;

    if ( queue_depth( q ) == 0 ) {

        unguard_q_memory( q );
        return SH_ERR_EMPTY;
    }

    *timestamp = *(struct timespec *) &array[ EMPTY_SEC ];
    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_head -- time and unique id of the oldest item on the queue

    Reads the item at the front of the item queue without removing it: the
    oldest item, so its age is the current time (CLOCK_REALTIME, the clock
    that stamps items) less added. In adaptive LIFO mode, items added while
    the depth was at or above the level are kept on a stack and removed first;
    the item reported is still the front of the queue, and only if every item
    is on the stack is it the top of the stack, the newest.

    Two reads that return the same id saw the same item at the front: nothing
    was removed from the front between them. Ids are unique but not
    consecutive, so their difference is not a count of items.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q or added is NULL
    SH_ERR_EMPTY    if the queue is empty
*/
extern sh_status_e shr_q_head(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    struct timespec *added,     // set to the time the item was added -- not NULL
    long *id                    // set to the unique id of the item, or NULL

)   {

    if ( q == NULL || added == NULL ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    struct timespec ts;
    long uid = 0;
    int found;

    do {

        found = read_first_item( q, HEAD, HEAD_CNT, false, &ts, &uid );

        if ( found == 0 ) {

            found = read_first_item( q, STACK_HEAD, STACK_HD_CNT, true, &ts, &uid );

            // an item may have been added to the item queue since the first
            // look, and the last one have left the stack before the second:
            // look again, unless both were empty at one moment (spec/
            // queue_head_empty_wm.qnt, qhe_two_looks)
            if ( found == 0 && !confirmed_empty( q ) ) {

                found = -1;
            }
        }

    } while ( found < 0 );

    unguard_q_memory( q );

    if ( found == 0 ) {

        return SH_ERR_EMPTY;
    }

    *added = ts;

    if ( id != NULL ) {

        *id = uid;
    }

    return SH_OK;
}


/*
    shr_q_discard  -- discard items that exceed expiration time limit

    Note:  default on creation is to NOT discard, even if time limit is set

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL

*/
extern sh_status_e shr_q_discard(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    bool flag                   // true will cause items to be discarded

)   {

    if (q == NULL) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    if (flag) {

        set_flag(q->current->array, FLAG_DISCARD_EXPIRED);

    } else {

        clear_flag(q->current->array, FLAG_DISCARD_EXPIRED);
    }

    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_will_discard -- tests to see if queue will discard expired items

    returns true if expired items will be discarded, otherwise false
*/
extern bool shr_q_will_discard(

    shr_q_s *q                  // pointer to queue struct -- not NULL

)   {

    if ( q == NULL ) {

        return false;
    }

    guard_q_memory( q );

    bool result = is_discard_on_expire( q->current->array );

    unguard_q_memory( q );
    return result;
}


/*
    shr_q_limit_lifo  -- treat depth limit as limit for adaptive LIFO behavior

    Once depth limit is reached, items will be processed in LIFO rather
    than FIFO ordering.  If depth limit is set to 0, or otherwise defaults to 0,
    all items on queue will be processed in LIFO rather than FIFO order.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL

*/
extern sh_status_e shr_q_limit_lifo(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    bool flag                   // true will turn on adaptive LIFO behavior

)   {

    if ( q == NULL ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    if ( flag ) {

        set_flag( q->current->array, FLAG_LIFO_ON_LEVEL );

    } else {

        clear_flag( q->current->array, FLAG_LIFO_ON_LEVEL );
    }

    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_will_lifo -- tests to see if queue will use adaptive LIFO

    returns true if queue will use adaptive LIFO, otherwise false
*/
extern bool shr_q_will_lifo(

    shr_q_s *q                  // pointer to queue struct -- not NULL

)   {

    if ( q == NULL ) {

        return false;
    }

    guard_q_memory( q );

    bool result = is_adaptive_lifo( q->current->array );

    unguard_q_memory( q );
    return result;
}


/*
    shr_q_subscribe  -- enable previously disabled event

    Note:  default on creation is that if there is a monitoring process then
    all events are disabled and there must be subscription to see them

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL

*/
extern sh_status_e shr_q_subscribe(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    sq_event_e event            // event to enable

)   {

    if ( q == NULL ) {

        return SH_ERR_ARG;
    }

    long flag = get_event_flag( event );
    guard_q_memory( q );

    if ( flag ) {

        set_flag( q->current->array, flag );
    }

    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_unsubscribe  -- disable previously enabled event

    Note:  default on creation is that if there is a monitoring process then
    all events are disabled and there must be subscription to see them

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL

*/
extern sh_status_e shr_q_unsubscribe(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    sq_event_e event            // event to disable

)   {

    if ( q == NULL ) {

        return SH_ERR_ARG;
    }

    long flag = get_event_flag( event );
    guard_q_memory( q );

    if ( flag ) {

        clear_flag( q->current->array, flag );
    }

    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_is_subscribed -- tests a single event to see if it will be generated

    returns true if event has subscription, otherwise false
*/
extern bool shr_q_is_subscribed(

    shr_q_s *q,             // pointer to queue struct -- not NULL
    sq_event_e event        // event to disable

)   {

    if ( q == NULL || event == SQ_EVNT_NONE || event == SQ_EVNT_ALL ) {

        return false;
    }

    guard_q_memory( q );

    bool result = !event_disabled( q->current->array, event );

    unguard_q_memory( q );
    return result;
}


/*
    shr_q_prod -- activates at least one blocked caller if there are blocked
    remove calls

    Every remove call that is blocked now returns SH_ERR_EMPTY, unless it finds
    an item. Each one releases the next; one that misses its turn returns
    within RECHECK_SEC. Calls made after this one block as usual.

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL
    SH_ERR_STATE    if q is immutable or read only or q corrupted
*/
extern sh_status_e shr_q_prod(

    shr_q_s *q      // pointer to queue struct -- not NULL

)   {

    if ( q == NULL ) {

        return SH_ERR_ARG;

    }

    guard_q_memory( q );

    long *array = q->current->array;

    (void) AFA( &array[ PRODS ], 1 );

    while ( sem_post( (sem_t*) &array[ DEQ_SEM ] ) < 0 ) {

        if ( errno == EINVAL ) {

            unguard_q_memory( q );
            return SH_ERR_STATE;
        }
    }

    unguard_q_memory( q );
    return SH_OK;
}


/*
    shr_q_call_count -- returns count of blocked remove calls, or -1 if it fails

*/
extern long shr_q_call_count(

    shr_q_s *q      // pointer to queue struct -- not NULL

)   {

    if ( q == NULL ) {

        return -1;
    }

    guard_q_memory( q );

    long *array = q->current->array;
    long unblocks = array[ CALL_UNBLOCKS ];
    long result = array[ CALL_BLOCKS ] - unblocks;

    unguard_q_memory( q );
    return result;
}


/*
    shr_q_target_delay -- sets target delay and activates CoDel algorithm

    Note: will automatically set discard items on expiration

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_ARG      if q is NULL

*/
extern sh_status_e shr_q_target_delay(

    shr_q_s *q,                 // pointer to queue struct -- not NULL
    time_t seconds,             // delay number of seconds
    long nanoseconds            // delay number of nanoseconds

)   {

    if ( q == NULL ) {

        return SH_ERR_ARG;
    }

    guard_q_memory( q );

    long *array = q->current->array;
    struct timespec prev;
    DWORD next;
    next.low = seconds;
    next.high = nanoseconds;

    do {

        prev.tv_sec = array[ TARGET_SEC ];
        prev.tv_nsec = array[ TARGET_NSEC ];

    } while ( !DWCAS( (DWORD*) &array[ TARGET_SEC ], (DWORD*) &prev, next ) );

    unguard_q_memory( q );
    return shr_q_discard( q, true );
}


/*
    shr_q_is_valid -- returns true if name is a valid queue

    returns true if shared memory file is valid queue, otherwise, false
*/
extern bool shr_q_is_valid(

    char const * const name // name of q as a null terminated string -- not NULL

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

    if ( memcmp( &array[ OBJ ], SHRQ, sizeof(SHRQ) - 1 ) != 0 ) {

        munmap( array, size );
        close( fd );
        return false;
    }

    if ( array[ VERSION ] != QVERSION ) {

        munmap( array, size );
        close( fd );
        return false;
    }

    munmap( array, size );
    close( fd );
    return true;
}

/*
    killtest -- what a process killed in the middle of a queue call leaves

    usage: shrq_killtest [<random kills>]        (default 10000, 0 for none)

    1. Runs one call in a child under ptrace, kills the child after its first
       instruction, then after its second, and so on to the end of the call,
       each time on a new queue. After each kill a remove must reach every
       item, in order, the count must agree, the whole depth must be there to
       fill again, and no event may be stuck.

    2. Processes that add and remove, most of them asleep on a full or an empty
       queue, are killed with SIGKILL at random and replaced. Items must keep
       moving, none may be delivered twice, no more may be missing than readers
       were killed, and at the end the queue must be empty with all its room.

    Prints PASSED or FAILED, and exits non-zero on failure. Part 1 is left out
    where a call cannot be single-stepped (an atomic operation made of a
    load-exclusive and store-exclusive pair never completes).
*/
#define _GNU_SOURCE
#include <sched.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/ptrace.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <shared_q.h>

#define ROOM 3              // max depth in part 1
#define MAX_STEPS 50000     // more: the call cannot be stepped

typedef enum { ADD, REMOVE, EVENT } op_e;

static char name[ 64 ];


static bool take( shr_q_s *q, long *value ) {

    void *buffer = NULL;
    size_t size = 0;
    sq_item_s item = shr_q_remove( q, &buffer, &size );

    if ( item.status == SH_OK ) {

        *value = *(long*) item.value;
    }

    free( buffer );
    return item.status == SH_OK;
}


static shr_q_s *new_queue( op_e op, bool lifo ) {

    shr_q_s *q = NULL;

    if ( shr_q_create( &q, name, ROOM, SQ_READWRITE ) != SH_OK ) {

        perror( "shr_q_create" );
        exit( 2 );
    }

    if ( lifo ) {

        shr_q_level( q, 1 );
        shr_q_limit_lifo( q, true );
    }

    // in LIFO mode the second item is on the stack
    int items = ( op == EVENT ) ? 0 : lifo ? 2 : 1;

    for ( long v = 1; v <= items; v++ ) {

        shr_q_add( q, &v, sizeof(v) );
    }

    if ( op == EVENT ) {

        shr_q_subscribe( q, SQ_EVNT_NONEMPTY );
    }

    return q;
}


/*
    run op in a child for n instructions, then kill it

    returns true if the call ended first; *steps is the number made
*/
static bool step_and_kill( shr_q_s *q, op_e op, long n, long *steps ) {

    pid_t pid = fork();

    if ( pid == 0 ) {

        void *buffer = malloc( 256 );
        size_t size = 256;
        long v = 3;
        ptrace( PTRACE_TRACEME, 0, NULL, NULL );
        raise( SIGSTOP );

        if ( op == REMOVE ) {

            shr_q_remove( q, &buffer, &size );

        } else {

            shr_q_add( q, &v, sizeof(v) );
        }

        raise( SIGUSR1 );
        _exit( 0 );
    }

    int status = 0;
    bool ended = false;
    waitpid( pid, &status, 0 );

    for ( *steps = 0; *steps < n && !ended; ( *steps )++ ) {

        if ( ptrace( PTRACE_SINGLESTEP, pid, NULL, NULL ) < 0 ) {

            perror( "ptrace" );
            kill( pid, SIGKILL );
            exit( 2 );
        }

        waitpid( pid, &status, 0 );
        ended = !WIFSTOPPED( status ) || WSTOPSIG( status ) == SIGUSR1;
    }

    kill( pid, SIGKILL );
    waitpid( pid, &status, 0 );
    return ended;
}


// returns what is wrong with the queue a killed child left, or NULL
static const char *inspect( shr_q_s *q, op_e op, bool lifo ) {

    struct timespec added;
    long id, v, last = 0;
    long count = shr_q_count( q );
    int got = 0;

    if ( op == EVENT ) {

        while ( shr_q_event( q ) != SQ_EVNT_NONE );
        shr_q_unsubscribe( q, SQ_EVNT_NONEMPTY );
        shr_q_subscribe( q, SQ_EVNT_EMPTY );
        v = 1;
        shr_q_add( q, &v, sizeof(v) );
        while ( take( q, &v ) );

        // an event stuck before now comes out in place of this one
        return shr_q_event( q ) == SQ_EVNT_EMPTY ? NULL : "event stranded";
    }

    while ( take( q, &v ) ) {

        if ( !lifo && v <= last ) {

            return "out of order";
        }

        last = v;
        got++;
    }

    if ( shr_q_head( q, &added, &id ) == SH_OK ) {

        return "item stranded";
    }

    if ( got != count || shr_q_count( q ) != 0 ) {

        return "count wrong";
    }

    for ( v = 1; shr_q_add( q, &v, sizeof(v) ) == SH_OK; v++ );

    if ( v - 1 != ROOM ) {

        return "room lost";
    }

    for ( got = 0; take( q, &v ); got++ );
    return got == ROOM ? NULL : "later items stranded";
}


static bool every_step( const char *what, op_e op, bool lifo ) {

    long steps = 0, bad = 0, first = 0, n = 0;
    const char *why = NULL;
    shr_q_s *q = new_queue( op, lifo );
    bool ended = step_and_kill( q, op, MAX_STEPS, &steps );
    shr_q_destroy( &q );

    if ( !ended ) {

        printf( "%-12s cannot be single-stepped here, left out\n", what );
        return true;
    }

    for ( ended = false; !ended; ) {

        q = new_queue( op, lifo );
        ended = step_and_kill( q, op, ++n, &steps );
        const char *problem = inspect( q, op, lifo );
        shr_q_destroy( &q );

        if ( problem != NULL && bad++ == 0 ) {

            first = n;
            why = problem;
        }
    }

    if ( bad ) {

        printf( "%-12s killed after each of %ld instructions: %ld bad, the "
                "first after %ld: %s\n", what, n, bad, first, why );

    } else {

        printf( "%-12s killed after each of %ld instructions: ok\n", what, n );
    }

    return bad == 0;
}


/*
    run every_step in a process of its own, on the i-th CPU allowed: parent and
    child take turns at every instruction, which is much faster on one CPU
*/
static pid_t start_every_step( int i, const char *what, op_e op, bool lifo ) {

    pid_t pid = fork();

    if ( pid != 0 ) {

        return pid;
    }

    cpu_set_t allowed, one;

    if ( sched_getaffinity( 0, sizeof(allowed), &allowed ) == 0 ) {

        i %= CPU_COUNT( &allowed );

        for ( int cpu = 0; cpu < CPU_SETSIZE; cpu++ ) {

            if ( CPU_ISSET( cpu, &allowed ) && i-- == 0 ) {

                CPU_ZERO( &one );
                CPU_SET( cpu, &one );
                (void) sched_setaffinity( 0, sizeof(one), &one );
            }
        }
    }

    snprintf( name, sizeof(name), "killtest_%d", (int) getpid() );
    _exit( every_step( what, op, lifo ) ? 0 : 1 );
}


#define WRITERS 4
#define READERS 4
#define PROCS ( WRITERS + READERS )
#define DEPTH 8
#define MAX_ITEMS ( 1L << 26 )

typedef struct {

    volatile long next;                 // last item number given out
    volatile long added;                // adds that returned
    volatile long got;                  // items delivered
    volatile long twice;                // items delivered again
    volatile int stop;
    volatile unsigned char seen[ MAX_ITEMS ];

} board_s;


static pid_t start( board_s *b, int i ) {

    pid_t pid = fork();

    if ( pid != 0 ) {

        return pid;
    }

    shr_q_s *q = NULL;
    struct timespec second = { 1, 0 };
    void *buffer = malloc( 64 );
    size_t size = 64;

    if ( shr_q_open( &q, name, i < WRITERS ? SQ_WRITE_ONLY : SQ_READ_ONLY ) != SH_OK ) {

        _exit( 3 );
    }

    while ( i < WRITERS && !b->stop ) {

        long v = __sync_add_and_fetch( &b->next, 1 );

        if ( v >= MAX_ITEMS ) {

            break;
        }

        while ( !b->stop ) {

            if ( shr_q_add_timedwait( q, &v, sizeof(v), &second ) == SH_OK ) {

                __sync_fetch_and_add( &b->added, 1 );
                break;
            }
        }
    }

    while ( i >= WRITERS ) {

        sq_item_s item = shr_q_remove_wait( q, &buffer, &size );

        if ( item.status == SH_OK ) {

            __sync_fetch_and_add( &b->got, 1 );

            if ( __sync_fetch_and_add( &b->seen[ *(long*) item.value ], 1 ) ) {

                __sync_fetch_and_add( &b->twice, 1 );
            }
        }
    }

    _exit( 0 );
}


// wait up to 5 seconds for more items than before to be delivered
static bool moving( board_s *b ) {

    long before = b->got;

    for ( int ms = 0; ms < 5000; ms++ ) {

        if ( b->got > before + DEPTH ) {

            return true;
        }

        usleep( 1000 );
    }

    return false;
}


static bool random_kills( long kills ) {

    board_s *b = mmap( NULL, sizeof(board_s), PROT_READ | PROT_WRITE,
                       MAP_SHARED | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0 );
    shr_q_s *q = NULL;
    pid_t pids[ PROCS ];
    long killed[ 2 ] = { 0, 0 };        // readers, writers
    long lowest = 0, highest = 0, n = 0;
    bool ok = true;

    if ( b == MAP_FAILED ||
         shr_q_create( &q, name, DEPTH, SQ_READWRITE ) != SH_OK ) {

        perror( "random kills" );
        exit( 2 );
    }

    for ( int i = 0; i < PROCS; i++ ) {

        pids[ i ] = start( b, i );
    }

    srand( getpid() );

    while ( ok && n < kills && b->next < MAX_ITEMS - 1 ) {

        struct timespec ts = { 0, 50000 + rand() % 300000 };
        nanosleep( &ts, NULL );
        int i = rand() % PROCS;
        kill( pids[ i ], SIGKILL );
        waitpid( pids[ i ], NULL, 0 );
        killed[ i < WRITERS ]++;
        pids[ i ] = start( b, i );

        long count = shr_q_count( q );
        lowest = count < lowest ? count : lowest;
        highest = count > highest ? count : highest;

        if ( ++n % 100 == 0 && b->next < MAX_ITEMS - 1 && !moving( b ) ) {

            printf( "random kills: nothing moves after %ld\n", n );
            ok = false;
        }
    }

    b->stop = 1;

    for ( int i = 0; i < WRITERS && ok; i++ ) {

        waitpid( pids[ i ], NULL, 0 );
    }

    for ( int ms = 0; ms < 5000 && shr_q_count( q ) != 0; ms++ ) {

        usleep( 1000 );
    }

    usleep( 100000 );       // for the last item to be counted

    for ( int i = 0; i < PROCS; i++ ) {

        kill( pids[ i ], SIGKILL );
        waitpid( pids[ i ], NULL, 0 );
    }

    struct timespec added;
    long id, v, left = shr_q_count( q ), missing = b->added - b->got;
    bool stuck = shr_q_head( q, &added, &id ) == SH_OK;
    for ( v = 1; shr_q_add( q, &v, sizeof(v) ) == SH_OK; v++ );

    printf( "random kills: %ld, %ld items; twice %ld, missing %ld (readers "
            "killed %ld), depth %ld to %ld; at the end %ld left, room %ld of %d\n",
            n, b->got, b->twice, missing, killed[ 0 ], lowest, highest, left,
            v - 1, DEPTH );

    ok = ok && b->twice == 0 && missing <= killed[ 0 ] && lowest >= 0 &&
         highest <= DEPTH && left == 0 && !stuck && v - 1 == DEPTH;

    shr_q_destroy( &q );
    munmap( b, sizeof(board_s) );
    return ok;
}


int main( int argc, char **argv ) {

    long kills = argc > 1 ? atol( argv[ 1 ] ) : 10000;
    bool ok = true;
    setvbuf( stdout, NULL, _IONBF, 0 );     // children must not repeat output
    snprintf( name, sizeof(name), "killtest_%d", (int) getpid() );

    pid_t pids[] = {
        start_every_step( 0, "add", ADD, false ),
        start_every_step( 1, "remove", REMOVE, false ),
        start_every_step( 2, "add lifo", ADD, true ),
        start_every_step( 3, "remove lifo", REMOVE, true ),
        start_every_step( 4, "add event", EVENT, false )
    };

    for ( int i = 0; i < 5; i++ ) {

        int status = 0;
        waitpid( pids[ i ], &status, 0 );
        ok &= WIFEXITED( status ) && WEXITSTATUS( status ) == 0;
    }

    if ( kills > 0 ) {

        ok &= random_kills( kills );
    }

    printf( "%s\n", ok ? "PASSED" : "FAILED" );
    return ok ? 0 : 1;
}

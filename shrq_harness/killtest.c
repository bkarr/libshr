/*
    killtest -- what a process killed in the middle of a queue call leaves

    usage: shrq_killtest [<random kills>]        (default 10000, 0 for none)

    1. Runs one call in a child under ptrace, kills the child after its first
       instruction, then after its second, and so on to the end of the call,
       each time on a new queue. After each kill a remove must reach every
       item, in order, the count must agree, the whole depth must be there to
       fill again, and no event may be stuck.

       The same for a process that creates a queue, map or skiplist, killed
       after every CREATE_STRIDE instructions: either there is none, and it can
       be created, or there is one, and it works.

       And a remove against an add stopped just after it linked its item: after
       every LOOK_STRIDE instructions of the remove another process looks at the
       queue, which finishes that add's work. The remove must not say the queue
       is empty.

       And a shr_q_head against another process that, after every LOOK_STRIDE
       instructions of it, adds an item to the item queue and then removes the
       only one on the stack. The queue is never empty, and shr_q_head must not
       say that it is.

       And a read of an event, after every LOOK_STRIDE instructions of it,
       against another that has just taken that event's node off the list and
       cleared it. The first must end as usual.

    2. Processes that add and remove, most of them asleep on a full or an empty
       queue, are killed with SIGKILL at random and replaced. Items must keep
       moving, none may be delivered twice, no more may be missing than readers
       were killed, and at the end the queue must be empty with all its room.

    Prints PASSED or FAILED, and exits non-zero on failure. Part 1 is left out
    where a call cannot be single-stepped (an atomic operation made of a
    load-exclusive and store-exclusive pair never completes).

    Link with -Wl,--wrap=clock_gettime (see __wrap_clock_gettime).
*/
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <sched.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/ptrace.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <shared_map.h>
#include <shared_q.h>
#include <shared_skiplist.h>

#define ROOM 3              // max depth in part 1
#define MAX_STEPS 50000     // more: the call cannot be stepped
#define CREATE_STRIDE 13    // a create is several times longer than an add
#define LOOK_STRIDE 3       // the fault this looks for was 16 instructions wide

#define EVENT_HEAD 120      // its slot in the queue, as in shared_q.c

typedef enum { ADD, REMOVE, EVENT, HEAD, TAKE } op_e;

static char name[ 64 ];


/*
    the clock, read with a system call by all of this program, libshr too

    The kernel's code to read it in the process itself (the vdso) starts again
    if the clock ticks meanwhile. On a busy machine, where one step of a call
    can take longer than a tick, a call that is stepped never got out of it, and
    the item it was to add was reported as one that a remove did not find.
*/
int __wrap_clock_gettime( clockid_t id, struct timespec *ts ) {

    return syscall( SYS_clock_gettime, id, ts );
}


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


// a child that stops, to be stepped, and then makes one call
static pid_t start_call( shr_q_s *q, op_e op ) {

    pid_t pid = fork();

    if ( pid != 0 ) {

        waitpid( pid, NULL, 0 );
        return pid;
    }

    void *buffer = malloc( 256 );
    size_t size = 256;
    long v = 1, id;
    struct timespec added;
    ptrace( PTRACE_TRACEME, 0, NULL, NULL );
    raise( SIGSTOP );

    if ( op == HEAD ) {

        _exit( shr_q_head( q, &added, &id ) );
    }

    if ( op == TAKE ) {

        _exit( shr_q_event( q ) );
    }

    _exit( op == REMOVE ? shr_q_remove( q, &buffer, &size ).status :
                          shr_q_add( q, &v, sizeof(v) ) );
}


// one instruction of a child; returns false if it has ended
static bool step( pid_t pid, int *status ) {

    if ( ptrace( PTRACE_SINGLESTEP, pid, NULL, NULL ) < 0 ) {

        perror( "ptrace" );
        kill( pid, SIGKILL );
        exit( 2 );
    }

    waitpid( pid, status, 0 );
    return WIFSTOPPED( *status );
}


/*
    an add stopped once its item is linked, a remove, and after n instructions
    of that a look at the queue by this process, which moves TAIL on

    returns what the remove returned, or -1 if a call cannot be stepped;
    *ended is true if the remove ended first
*/
static int remove_beside_add( long n, bool *ended ) {

    struct timespec added;
    long id;
    int status = 0, result = -1;
    shr_q_s *q = new_queue( EVENT, false );     // no items
    pid_t adder = start_call( q, ADD );

    for ( long i = 0; i < MAX_STEPS && shr_q_count( q ) == 0; i++ ) {

        if ( !step( adder, &status ) ) {

            break;
        }
    }

    *ended = false;

    if ( shr_q_count( q ) == 1 && WIFSTOPPED( status ) ) {

        pid_t remover = start_call( q, REMOVE );

        for ( long i = 0; i < n && !*ended; i++ ) {

            *ended = !step( remover, &status );
        }

        if ( !*ended && n < MAX_STEPS ) {

            shr_q_head( q, &added, &id );
            ptrace( PTRACE_CONT, remover, NULL, NULL );
            waitpid( remover, &status, 0 );
        }

        if ( WIFEXITED( status ) ) {

            result = WEXITSTATUS( status );

        } else {

            kill( remover, SIGKILL );
            waitpid( remover, NULL, 0 );
        }
    }

    kill( adder, SIGKILL );
    waitpid( adder, NULL, 0 );
    shr_q_destroy( &q );
    return result;
}


/*
    a shr_q_head of a queue with one item, on the stack, and after n instructions
    of it an add to the item queue and a remove, which takes the one on the stack

    returns what shr_q_head returned, or -1 if it cannot be stepped; *ended is
    true if it ended first
*/
static int head_beside_move( long n, bool *ended ) {

    struct timespec old = { 0, 1 };
    long v = 3, got = 0;
    int status = 0, result = -1;
    shr_q_s *q = new_queue( ADD, true );        // 1 on the queue, 2 on the stack
    shr_q_clean( q, &old );                     // only looks at the queue
    pid_t looker = start_call( q, HEAD );
    *ended = false;

    for ( long i = 0; i < n && !*ended; i++ ) {

        *ended = !step( looker, &status );
    }

    if ( !*ended && n < MAX_STEPS ) {

        shr_q_level( q, ROOM );                 // the next one on the queue

        if ( shr_q_add( q, &v, sizeof(v) ) != SH_OK || !take( q, &got ) ||
             got != 2 || shr_q_count( q ) != 1 ) {

            printf( "the item was not moved\n" );
            exit( 2 );
        }

        ptrace( PTRACE_CONT, looker, NULL, NULL );
        waitpid( looker, &status, 0 );
    }

    if ( WIFEXITED( status ) ) {

        result = WEXITSTATUS( status );

    } else {

        kill( looker, SIGKILL );
        waitpid( looker, NULL, 0 );
    }

    shr_q_destroy( &q );
    return result;
}


/*
    a read of the only event, and after n instructions of it another, stopped
    once it has cleared the node that the first may have found at the head

    returns SH_OK if the first ended by itself, or -1 if it did not, or cannot be
    stepped; *ended is true if it ended before n instructions
*/
static int event_beside_event( long n, bool *ended ) {

    long v = 1;
    int status = 0, other = 0;
    shr_q_s *q = new_queue( EVENT, false );
    shr_q_add( q, &v, sizeof(v) );              // makes the event
    int fd = shm_open( name, O_RDONLY, 0 );
    struct stat st = { 0 };
    fstat( fd, &st );
    volatile long *array = mmap( NULL, st.st_size, PROT_READ, MAP_SHARED, fd, 0 );

    if ( array == MAP_FAILED ) {

        perror( "the queue cannot be read" );
        exit( 2 );
    }

    long node = array[ EVENT_HEAD ];
    pid_t first = start_call( q, TAKE );
    *ended = false;

    for ( long i = 0; i < n && !*ended; i++ ) {

        *ended = !step( first, &status );
    }

    if ( !*ended && n < MAX_STEPS ) {

        pid_t second = start_call( q, TAKE );
        while ( array[ node ] != 0 && step( second, &other ) ) {

            continue;
        }

        ptrace( PTRACE_CONT, first, NULL, NULL );
        waitpid( first, &status, 0 );
        kill( second, SIGKILL );
        waitpid( second, NULL, 0 );
    }

    int result = SH_OK;

    if ( !WIFEXITED( status ) ) {

        result = -1;
        kill( first, SIGKILL );
        waitpid( first, NULL, 0 );
    }

    munmap( (void*) array, st.st_size );
    close( fd );
    shr_q_destroy( &q );
    return result;
}


static bool every_look( const char *what, int (*call)( long, bool* ) ) {

    long bad = 0, first = 0, n = 0;
    bool ended = false;

    if ( call( MAX_STEPS, &ended ) < 0 ) {

        printf( "%-12s cannot be single-stepped here, left out\n", what );
        return true;
    }

    for ( ended = false; !ended; ) {

        n += LOOK_STRIDE;

        if ( call( n, &ended ) != SH_OK && bad++ == 0 ) {

            first = n;
        }
    }

    if ( bad ) {

        printf( "%-12s another acts at each of %ld points: %ld times wrong, "
                "the first after %ld instructions\n", what, n / LOOK_STRIDE, bad, first );

    } else {

        printf( "%-12s another acts at each of %ld points: ok\n", what, n / LOOK_STRIDE );
    }

    return bad == 0;
}


static bool create( char kind ) {

    shr_q_s *q = NULL;
    shr_map_s *map = NULL;
    shr_sl_s *sl = NULL;

    switch ( kind ) {

        case 'q': return shr_q_create( &q, name, ROOM, SQ_READWRITE ) == SH_OK;
        case 'm': return shr_map_create( &map, name, 0 ) == SH_OK;
        default: return shr_sl_create( &sl, name, 0, SL_FAIL_WHEN_FULL ) == SH_OK;
    }
}


// open the object by name and use it
static bool works( char kind ) {

    void *buffer = NULL;
    size_t size = 0;
    uint8_t *key = (uint8_t*) "key";
    bool ok = false;

    if ( kind == 'q' ) {

        shr_q_s *q = NULL;
        long v = 1, added = 0;

        if ( shr_q_open( &q, name, SQ_READWRITE ) == SH_OK ) {

            while ( shr_q_add( q, &v, sizeof(v) ) == SH_OK ) {

                added++;
            }

            ok = added == ROOM && take( q, &v ) && v == 1;
            shr_q_close( &q );
        }

    } else if ( kind == 'm' ) {

        shr_map_s *map = NULL;

        if ( shr_map_open( &map, name ) == SH_OK ) {

            ok = shr_map_put( map, key, 3, "v", 1, &buffer, &size ).status == SH_OK &&
                 shr_map_get( map, key, 3, &buffer, &size ).status == SH_OK;
            shr_map_close( &map );
        }

    } else {

        shr_sl_s *sl = NULL;

        if ( shr_sl_open( &sl, name ) == SH_OK ) {

            ok = shr_sl_put( sl, key, 3, key, 3, &buffer, &size ).status == SH_OK &&
                 shr_sl_get( sl, key, 3, &buffer, &size ).status == SH_OK;
            shr_sl_close( &sl );
        }
    }

    free( buffer );
    return ok;
}


// delete the hidden file of a creator that was killed
static void sweep( pid_t pid ) {

    char prefix[ 64 ];
    snprintf( prefix, sizeof(prefix), ".shr_new_%d_", (int) pid );
    DIR *dir = opendir( "/dev/shm" );
    struct dirent *entry;

    while ( dir != NULL && ( entry = readdir( dir ) ) != NULL ) {

        if ( strncmp( entry->d_name, prefix, strlen( prefix ) ) == 0 ) {

            shm_unlink( entry->d_name );
        }
    }

    if ( dir != NULL ) {

        closedir( dir );
    }
}


/*
    let a process create the object, kill it after steps instructions

    returns true if it had finished by then
*/
static bool create_and_kill( char kind, long steps ) {

    bool ended = false;
    int status = 0;
    pid_t pid = fork();

    if ( pid == 0 ) {

        ptrace( PTRACE_TRACEME, 0, NULL, NULL );
        raise( SIGSTOP );
        create( kind );
        raise( SIGUSR1 );
        _exit( 0 );
    }

    waitpid( pid, &status, 0 );

    for ( long i = 0; i < steps && !ended; i++ ) {

        ptrace( PTRACE_SINGLESTEP, pid, NULL, NULL );
        waitpid( pid, &status, 0 );
        ended = !WIFSTOPPED( status ) || WSTOPSIG( status ) == SIGUSR1;
    }

    kill( pid, SIGKILL );
    waitpid( pid, &status, 0 );
    sweep( pid );
    return ended;
}


static bool every_create( const char *what, char kind ) {

    long bad = 0, first = 0, n = 0;
    int status = 0;
    bool steppable = create_and_kill( kind, MAX_STEPS );
    shm_unlink( name );

    if ( !steppable ) {

        printf( "%-12s cannot be single-stepped here, left out\n", what );
        return true;
    }

    for ( bool ended = false; !ended; ) {

        n += CREATE_STRIDE;
        ended = create_and_kill( kind, n );

        // in a child, as a half made object can crash or hang its user
        pid_t pid = fork();

        if ( pid == 0 ) {

            alarm( 5 );
            create( kind );         // refused if there is one
            _exit( works( kind ) ? 0 : 1 );
        }

        waitpid( pid, &status, 0 );
        shm_unlink( name );

        if ( ( !WIFEXITED( status ) || WEXITSTATUS( status ) != 0 ) && bad++ == 0 ) {

            first = n;
        }
    }

    if ( bad ) {

        printf( "%-12s killed at each of %ld points: %ld unusable, the first "
                "after %ld instructions\n", what, n / CREATE_STRIDE, bad, first );

    } else {

        printf( "%-12s killed at each of %ld points: ok\n", what, n / CREATE_STRIDE );
    }

    return bad == 0;
}


/*
    run every_step, or every_look if kind is 'l', or every_create if it is
    another letter, in a process of its own, on the i-th CPU allowed: parent and
    child take turns at every instruction, which is much faster on one CPU
*/
static pid_t start_every_step( int i, const char *what, op_e op, bool lifo,
                               char kind ) {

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

    prctl( PR_SET_PDEATHSIG, SIGKILL );     // no longer than the test itself

    if ( kind == 'l' ) {

        _exit( every_look( what, op == HEAD ? head_beside_move :
                                 op == TAKE ? event_beside_event :
                                              remove_beside_add ) ? 0 : 1 );
    }

    if ( kind ) {

        _exit( every_create( what, kind ) ? 0 : 1 );
    }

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
        start_every_step( 0, "add", ADD, false, 0 ),
        start_every_step( 1, "remove", REMOVE, false, 0 ),
        start_every_step( 2, "add lifo", ADD, true, 0 ),
        start_every_step( 3, "remove lifo", REMOVE, true, 0 ),
        start_every_step( 4, "add event", EVENT, false, 0 ),
        start_every_step( 5, "create queue", ADD, false, 'q' ),
        start_every_step( 6, "create map", ADD, false, 'm' ),
        start_every_step( 7, "create slist", ADD, false, 's' ),
        start_every_step( 8, "remove, add", REMOVE, false, 'l' ),
        start_every_step( 9, "head, move", HEAD, false, 'l' ),
        start_every_step( 10, "two events", TAKE, false, 'l' )
    };

    for ( int i = 0; i < (int) ( sizeof(pids) / sizeof(pids[ 0 ]) ); i++ ) {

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

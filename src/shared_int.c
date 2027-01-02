/*
The MIT License (MIT)

Copyright (c) 2018-2024 Bryan Karr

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
#include <linux/limits.h>
#include <stdio.h>
#include <sys/mman.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include "shared_int.h"


// define useful integer constants (mostly sizes and offsets)
enum shr_int_constants
{

    IDX_SIZE = 4,           // index node slot count

};


/*
    convert_to_status -- converts errno value to sh_status_e value

    returns sh_status_e:

    SH_ERR_ARG      invalid argument
    SH_ERR_ACCESS   permission denied or operation not permitted
    SH_ERR_EXIST    no such file or file exists
    SH_ERR_SYS      input/output error or too many open files
    SH_ERR_NOMEM    not enough memory, or no room in /dev/shm
    SH_ERR_PATH     problem with name too long, or with path
    SH_ERR_STATE    errno value not recognized
*/
extern sh_status_e convert_to_status(

    int err                 // errno value

)   {

    switch( err ) {

        case EINVAL :

            return SH_ERR_ARG;

        case EPERM :
        case EACCES :

            return SH_ERR_ACCESS;

        case EEXIST :
        case ENOENT :

            return SH_ERR_EXIST;

        case ENOMEM :
        case ENOSPC :

            return SH_ERR_NOMEM;

        case EBADF :
        case ELOOP :
        case ENOTDIR :
        case ENAMETOOLONG :

            return SH_ERR_PATH;

        case ENFILE:
        case EMFILE:
        case EIO :

            return SH_ERR_SYS;

        default :

            return SH_ERR_STATE;
    }
}


/*
    validate_name -- insure name is string of valid length

    returns sh_status_e:

    SH_OK           on success
    SH_ERR_PATH     if name is invalid

*/
extern sh_status_e validate_name(

    char const * const name

)   {

    if ( name == NULL ) {

        return SH_ERR_PATH;
    }

    size_t len = strlen( name );

    if ( len == 0 ) {

        return SH_ERR_PATH;
    }

    if ( len > PATH_MAX ) {

        return SH_ERR_PATH;
    }

    return SH_OK;
}


/*
    build_file_path -- builds path to shared memory file in buffer

    effects:

    buffer is cleared for length, and the name of the shared memory
    file is appended to shared memory directory in the buffer
*/
static void build_file_path(

    char const * const name,        // name string of shared memory file
    char *buffer,                   // buffer
    int size                        // buffer size

)   {

    // initialize buffer
    memset( buffer, 0, size );

    // copy shared memory directory
    memcpy( buffer, SHR_OBJ_DIR, sizeof(SHR_OBJ_DIR) );

    // index to end of data in buffer
    int index = sizeof(SHR_OBJ_DIR) - 1;

    // does name start with '/'?
    if ( name[ 0 ] == '/' ) {

        // backup in buffer
        index--;
    }

    // copy name into buffer
    memcpy( &buffer[ index ], name, strlen( name ) );
}


/*
    validate_existence -- validate that shared memory file does exist

    effects:

    if size pointer is not NULL, the size field will be zero on error,
    otherwise, it will contain the size of the existing shared memory file

    returns sh_status_e:

    SH_OK           shared memory file exists
    SH_ERR_ARG      invalid argument
    SH_ERR_ACCESS   permission denied or operation not permitted
    SH_ERR_EXIST    no such file or file exists
    SH_ERR_SYS      input/output error
    SH_ERR_NOMEM    not enough memory
    SH_ERR_PATH     problem with name too long, or with path
    SH_ERR_STATE    size != NULL and file has a length, or length is not page
                    size multiple
*/
extern sh_status_e validate_existence(

    char const * const name,        // name string of shared memory file
    size_t *size                    // pointer to size field -- possibly NULL

)   {

    if ( size ) {

        *size = 0;
    }

    if ( name == NULL ) {

        return SH_ERR_ARG;
    }

    // build file path
    int bsize = sizeof(SHR_OBJ_DIR) + strlen( name );
    char nm_buffer[ bsize ];
    build_file_path( name, &nm_buffer[ 0 ], bsize );

    // check file status
    struct stat statbuf;
    int rc = stat( &nm_buffer[ 0 ], &statbuf );
    if ( rc < 0 ) {

        // error performing stat
        return convert_to_status( errno );
    }

    if ( size == NULL || !S_ISREG( statbuf.st_mode ) ) {

        return SH_ERR_STATE;
    }

    *size = statbuf.st_size;
    if ( ( *size < PAGE_SIZE ) || ( *size % PAGE_SIZE != 0 ) ) {

        return SH_ERR_STATE;
    }

    return SH_OK;
}

/*
    init_base_struct -- allocate and initialize the sh_base_s struct

    effects:

    if allocation and initialization succeeds, *base with have a valid
    pointer to struct, otherwise, on error *base will be NULL

    returns sh_status_e:

    SH_OK           successful allocation/initialization
    SH_ERR_NOMEM    not enough memory
*/
static sh_status_e init_base_struct(

    shr_base_s **base,      // address of base struct pointer -- not NULL
    size_t size,            // size of structure to allocate
    char const * const name,// name of base as a null terminated string -- not NULL
    int prot,               // protection indicators
    int flags               // sharing flags

)   {

    // allocate base structure
    *base = calloc( 1, size );
    if ( *base == NULL ) {

        return SH_ERR_NOMEM;
    }

    // initialize base structure
    (*base)->name = strdup( name );
    if ( (*base)->name == NULL ) {

        free( *base );
        *base = NULL;
        return SH_ERR_NOMEM;
    }

    (*base)->fd = -1;
    (*base)->prot = prot;
    (*base)->flags = flags;
    return SH_OK;
}

/*
    grow_file -- grow the backing file to at least size bytes

    Uses posix_fallocate, which is GROW-ONLY: it never shrinks a file that is
    already large enough. Plain ftruncate is absolute, so a thread working
    from a stale smaller size could shrink the file below a SIZE another
    thread already published, leaving an extent mapped past end-of-file ->
    SIGBUS on access.

    It also reserves the memory. After an ftruncate alone the first store to a
    page raises SIGBUS if /dev/shm is full.

    returns 0 if the file is now at least size bytes, otherwise an errno value
*/
static int grow_file(

    int fd,             // descriptor of shared memory object
    long size           // size in bytes

)   {

    int frc;
    while ( ( frc = posix_fallocate( fd, 0, size ) ) == EINTR ) {
        ; /* interrupted -- retry */
    }
    return frc;
}


/*
    allocate_shared_memory -- creates and sets initial size of shared memory object

    effects:

    on success, the shared memory object will exist and be set to the specified
    size, otherwise, no shared memory object will exist

    returns sh_status_e:

    SH_OK           successful open and sizing
    SH_ERR_PATH     invalid path name
    SH_ERR_EXIST    shared object already exists
    SH_ERR_NOMEM    no room for it in /dev/shm
*/
static sh_status_e allocate_shared_memory(

    shr_base_s *base,       // address of base struct pointer -- not NULL
    char const * const name,// name of base as a null terminated string -- not NULL
    long size               // requested size for shared memory object

)   {

    // create initial shared memory object
    base->fd = shm_open( name, O_RDWR | O_CREAT | O_EXCL, FILE_MODE );
    if ( base->fd < 0 ) {

        if ( errno == EINVAL ) {

            return SH_ERR_PATH;
        }

        return convert_to_status( errno );
    }

    // set initial size, with memory for all of it
    int err = grow_file( base->fd, size );
    if ( err != 0 ) {

        sh_status_e status = convert_to_status( err );
        shm_unlink( name );
        close( base->fd );
        base->fd = -1;
        return status;
    }

    return SH_OK;
}

/*
    create_extent -- creates new extent with mmapped array of specified size

    effects:

    *current will contain new extent instance with current->array pointing
    at mmapped memory array, otherwise, on error extent will not be allocated

    returns sh_status_e:

    SH_OK           successful extent mapping
    SH_ERR_NOMEM    not enough memory

*/
static sh_status_e create_extent(

    extent_s **current,     // address of extent pointer
    long slots,             // slots in extent
    int fd,                 // file descriptor
    int prot,               // protection indicators
    int flags               // sharing flags

)   {

    *current = calloc( 1, sizeof(extent_s) );
    if ( *current == NULL ) {

        return SH_ERR_NOMEM;
    }

    (*current)->size = slots << SZ_SHIFT;
    (*current)->slots = slots;

    (*current)->array = mmap( 0, (*current)->size, prot, flags, fd, 0 );
    if ( (*current)->array == (void*) -1 ) {

        sh_status_e status = convert_to_status( errno );
        free( *current );
        *current = NULL;
        return status;
    }

    return SH_OK;
}


/*
    Creating an object

    An object is made under a hidden name, and is given its own name with
    link() once it is complete.  So whoever can open an object finds all of it
    there, only one of several creators gets the name, and a creator killed on
    the way leaves the name free.  What it does leave is the hidden file, which
    nothing uses and which may be deleted.
*/


/*
    create_hidden_object -- creates and initializes base shared memory object
    under a hidden name

    effects:

    creates base structure with an extent that maps to an intitial allocation
    of shared memory

    returns sh_status_e:
    SH_OK           successful allocation/initialization
    SH_ERR_NOMEM    not enough memory
    SH_ERR_PATH     invalid path name

*/
extern sh_status_e create_hidden_object(

    shr_base_s **base,      // address of base struct pointer -- not NULL
    size_t size,            // size of structure to allocate
    char const * const name,// name it is to have -- not NULL
    long version            // version for memory layout

)   {

    if ( base == NULL || size < sizeof(shr_base_s) || name == NULL ) {

        return SH_ERR_ARG;
    }

    // publish_object uses name in a path: keep it in the directory
    if ( strchr( name[ 0 ] == '/' ? name + 1 : name, '/' ) != NULL ) {

        *base = NULL;
        return SH_ERR_PATH;
    }

    static long made = 0;
    char hidden[ 80 ];
    sh_status_e status;

    do {

        struct timespec now;
        clock_gettime( CLOCK_REALTIME, &now );
        snprintf( hidden, sizeof(hidden), "%s%ld_%ld_%ld_%ld", HIDDEN_PREFIX,
                  (long) getpid(), (long) now.tv_sec, (long) now.tv_nsec,
                  (long) AFA( &made, 1 ) );

        status = init_base_struct( base, size, hidden,
                                   PROT_READ | PROT_WRITE, MAP_SHARED );
        if ( status != SH_OK ) {

            return status;
        }

        status = allocate_shared_memory( *base, hidden, PAGE_SIZE );
        if ( status != SH_OK ) {

            free( (*base)->name );
            free( *base );
            *base = NULL;
        }

    } while ( status == SH_ERR_EXIST );

    if ( status != SH_OK ) {

        return status;
    }

    status = create_extent( &(*base)->current, PAGE_SIZE >> SZ_SHIFT,
                            (*base)->fd, (*base)->prot, (*base)->flags );
    if ( status != SH_OK ) {

        (*base)->current = NULL;
        discard_object( base );
        return status;
    }

    (*base)->prev = (*base)->current;

    // initialize base shared memory object
    (*base)->current->array[ SIZE ] = (*base)->current->slots;
    (*base)->current->array[ EXPAND_SIZE ] = (*base)->current->size;
    (*base)->current->array[ DATA_ALLOC ] = BASE;
    (*base)->current->array[ VERSION ] = version;

    return SH_OK;
}


/*
    publish_object -- gives a complete object its tag and its name

    On error the object is unchanged, and is for the caller to discard.

    returns sh_status_e:
    SH_OK           the object can now be opened by name
    SH_ERR_NOMEM    not enough memory
    SH_ERR_PATH     invalid path name
    SH_ERR_EXIST    an object of that name exists

*/
extern sh_status_e publish_object(

    shr_base_s *base,       // object from create_hidden_object -- not NULL
    char const * const name,// name to give it -- not NULL
    char const * const tag, // tag to initialize base shared memory structure
    int tag_len             // length of tag

)   {

    char *own = strdup( name );
    if ( own == NULL ) {

        return SH_ERR_NOMEM;
    }

    memcpy( &base->current->array[ OBJ ], tag, tag_len );

    int from_size = sizeof(SHR_OBJ_DIR) + strlen( base->name );
    int to_size = sizeof(SHR_OBJ_DIR) + strlen( name );
    char from[ from_size ];
    char to[ to_size ];
    build_file_path( base->name, from, from_size );
    build_file_path( name, to, to_size );

    if ( link( from, to ) < 0 ) {

        sh_status_e status = convert_to_status( errno );
        free( own );
        return status;
    }

    ( void ) shm_unlink( base->name );
    free( base->name );
    base->name = own;
    return SH_OK;
}


/*
    discard_object -- releases an object that was not published
*/
extern void discard_object(

    shr_base_s **base       // address of base struct pointer -- not NULL

)   {

    if ( (*base)->current != NULL ) {

        release_prev_extents( *base );
    }

    ( void ) release_mapped_memory( base );
    free( *base );
    *base = NULL;
}


/*
    create_base_object -- creates and publishes a base shared memory object

    returns sh_status_e:
    SH_OK           successful allocation/initialization
    SH_ERR_NOMEM    not enough memory
    SH_ERR_PATH     invalid path name
    SH_ERR_EXIST    shared object already exists

*/
extern sh_status_e create_base_object(

    shr_base_s **base,      // address of base struct pointer -- not NULL
    size_t size,            // size of structure to allocate
    char const * const name,// name of base as a null terminated string -- not NULL
    char const * const tag, // tag to initialize base shared memory structure
    int tag_len,            // length of tag
    long version            // version for memory layout

)   {

    if ( tag == NULL || tag_len <= 0 ) {

        return SH_ERR_ARG;
    }

    sh_status_e status = create_hidden_object( base, size, name, version );
    if ( status != SH_OK ) {

        return status;
    }

    status = publish_object( *base, name, tag, tag_len );
    if ( status != SH_OK ) {

        discard_object( base );
    }

    return status;
}


/*
    prime_list -- intializes linked list with a single empty item

    Note:  should only be called as part of intialization at creation
*/
extern void prime_list(

    shr_base_s *base,           // pointer to base struct -- not NULL
    long slot_count,            // size of item in array slots
    long head,                  // queue head slot number
    long head_counter,          // queue head gen counter
    long tail,                  // queue tail slot number
    long tail_counter           // queue tail gen counter

)   {

    long *array = base->current->array;
    view_s view = alloc_new_data( base, slot_count );
    array[ head ] = view.slot;
    array[ head_counter ] = AFA( &array[ ID_CNTR ], 1 );
    array[ tail ] = view.slot;
    array[ tail_counter ] = array[ head_counter ];

    // init item on queue
    array[ array[ head ] ] = array[ tail ];
    array[ array[ head ] + 1]  = array[ tail_counter ];
}


/*
    init_data_allocator -- initializes base structures needed for data
    allocation
*/
extern void init_data_allocator(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long start          // start location for data allocations

)   {

    long *array = base->current->array;
    array[ DATA_ALLOC ] = start;

    /*
     * Numbers start at 1. A node that is used again is cleared, and add_end
     * and fifo_add then store its slot and its number one after the other. If
     * the first spare node had the number 0, it would for that moment again be
     * what the free list's tail named at the start, and a process that read
     * the tail then could link its node to it, into whatever list it is put on
     * now (spec/node_lists_wm.qnt, nlw_first_before).
     */
    array[ ID_CNTR ] = 1;

    // intialize free index item pool
    prime_list( base, IDX_SIZE, FREE_HEAD, FREE_HD_CNT, FREE_TAIL, FREE_TL_CNT );
}


/*
    resize_extent -- resize current mapped extent to match shared memory
    object size

    effects:

    if the underlying shared memory object has been expanded, a new extent
    is created and appended as the current extent at the end of linked list
    of recent extents

    returns view_s where view.status:

    SH_OK           if view reflects latest state of current extent
    SH_ERR_NOMEM    if not enough memory to resize extent to match shared memory
*/
extern view_s resize_extent(

    shr_base_s *base,   // pointer to base struct -- not NULL
    extent_s *extent    // pointer to working extent -- not NULL

)   {

    view_s view = { .status = SH_OK, .slot =  0, .extent = base->current };

    // did another thread change current extent?
    if ( extent != view.extent ) {

        return view;
    }

    // did another process change size of shared object?
    long *array = view.extent->array;
    if ( extent->slots == array[ SIZE ] ) {

        // no, return current view
        return view;
    }

    // allocate next extent
    extent_s *next = NULL;
    view.status = create_extent( &next, array[ SIZE ], base->fd, base->prot,
                                 base->flags );
    if ( view.status != SH_OK ) {

        return view;

    }

    // update current extent
    extent_s *tail = view.extent;

    /*
     * Expected value MUST be a per-call stack local: CAS() writes the current
     * value back into *expected on failure. A shared/global expected variable
     * gets clobbered when concurrent threads sharing one handle race to grow
     * the same queue, corrupting subsequent resizes (drives base->current to
     * NULL -> SEGV). Inter-process producers each have a private handle and
     * never contend here, which is why this stayed latent. See regression
     * harness in token_monitor/volume_test3.py.
     */
    void *expected_next = NULL;
    if ( CAS( (long*) &tail->next, (long*) &expected_next, (long) next ) ) {

        (void) CAS( (long*) &base->current, (long*) &tail, (long) next );

    } else {

        (void) CAS( (long*) &base->current, (long*) &tail, (long) tail->next );
        munmap( next->array, next->size );
        free( next );
    }

    view.extent = base->current;
    return view;
}


/*
    calculate_realloc_size -- calculate page size needed based on
    number of slots missing

    returns new page aligned size
*/
static long calculate_realloc_size(

    extent_s *extent,   // pointer to current extent -- not NULL
    long slots          // number of slots to add

)   {

    // divide by page size, rounding up
    long current_pages = extent->size >> PAGE_SHIFT;
    long needed_pages = ( (slots << SZ_SHIFT) + PAGE_SIZE - 1 ) >> PAGE_SHIFT;
    return ( current_pages + needed_pages ) * PAGE_SIZE;
}


/*
    calculate_growth_size -- calculate page size to grow to, so that the
    number of expansions grows with the logarithm of the size of the object
    rather than with the size itself

    returns the larger of the minimum size and the current size plus a
    fraction of itself, page aligned
*/
static long calculate_growth_size(

    extent_s *extent,   // pointer to current extent -- not NULL
    long minimum        // size needed to satisfy the request

)   {

    long current_pages = extent->size >> PAGE_SHIFT;
    long size = ( current_pages + ( current_pages >> GROWTH_SHIFT ) ) * PAGE_SIZE;
    return ( size > minimum ) ? size : minimum;
}


/*
    expand -- expand the shared memory object without locking

    returns view_s where view.status:

    SH_OK           if view reflects latest state of current extent
    SH_ERR_NOMEM    if not enough memory to resize extent to match shared memory
*/
extern view_s expand(

    shr_base_s *base,   // pointer to base struct -- not NULL
    extent_s *extent,   // pointer to current extent -- not NULL
    long slots          // number of slots to add

)   {

    assert(base != NULL);
    assert(extent != NULL);
    assert(slots > 0);

    view_s view = { .status = SH_OK, .extent = extent };

    if ( extent != base->current ) {

        view.extent = base->current;
        return view;
    }

    atomictype *array = (atomictype*) extent->array;
    if ( extent->slots != array[ SIZE ] ) {

        return resize_extent( (shr_base_s*) base, extent );
    }

    // the size that satisfies this request, and the size to grow to, which
    // is larger once the object is big enough (modelled in spec/extent.qnt)
    long minimum = calculate_realloc_size( extent, slots );
    long size = calculate_growth_size( extent, minimum );
    long prev = array[ SIZE ] << SZ_SHIFT;

    // enforce size limit if specified: growth stops at the limit, and fails
    // only when the request itself does not fit
    if ( array[ MAX_SIZE ] != 0 && size > array[ MAX_SIZE ] ) {

        if ( minimum > array[ MAX_SIZE ] ) {

            view.status = SH_ERR_NOMEM;
            return view;
        }
        size = array[ MAX_SIZE ];
    }

    // Grow the backing file BEFORE the size is put in EXPAND_SIZE, so that
    // EXPAND_SIZE never names a size the file does not have. If the larger
    // size cannot be had, settle for what the request needs.
    if ( grow_file( base->fd, size ) != 0 ) {

        if ( size == minimum || grow_file( base->fd, minimum ) != 0 ) {

            view.status = SH_ERR_NOMEM;
            return view;
        }
        size = minimum;
    }

    // attempt to update expansion size
    if ( size > prev ) {

        (void) CAS( &array[ EXPAND_SIZE ], &prev, size );
    }

    // Whichever thread set EXPAND_SIZE grew the file to that size first, and
    // the file never shrinks, so it is at least target bytes long.
    long target = array[ EXPAND_SIZE ];

    // Publish SIZE only up to target. The file is >= target and never
    // shrinks, so SIZE stays <= the real file size for every concurrent
    // expander -- no extent is ever mapped beyond end-of-file.
    long tslots = target >> SZ_SHIFT;
    long sprev = array[ SIZE ];
    while ( sprev < tslots ) {

        if ( CAS( &array[ SIZE ], &sprev, tslots ) ) {

            break;

        }
        SPIN_PAUSE();

    }

    if ( extent->slots != array[ SIZE ] ) {

        view = resize_extent( (shr_base_s*) base, extent );
    }

    return view;
}


/*
    insure_in_range -- validates that slot is within the current extent

    effects:

    updates current extent if specified slot exceeds size of current extent

    returns view_s with view_s.status:

    SH_OK           slot is in current extent
    SH_ERR_NOMEM    not enough memory to map slot into extent
*/
extern view_s insure_in_range(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slot           // starting slot

)   {

    assert(base != NULL);
    assert(slot > 0);

    extent_s *current = base->current;

    /*
     * Loop until the slot fits. One call to resize_extent is not enough: when
     * threads share a handle, resize_extent can return an extent that another
     * thread mapped from an older, smaller array[ SIZE ], which may still be
     * too short for this slot.
     */
    while ( slot >= current->slots ) {

        view_s view = resize_extent( base, current );
        if ( view.status != SH_OK ) {

            return view;

        }

        if ( view.extent == current ) {

            // extent already matches array[ SIZE ], so slot is not a valid index
            return (view_s) { .status = SH_ERR_NOMEM, .slot = 0, .extent = current };

        }

        current = view.extent;
    }

    return (view_s) { .status = SH_OK, .slot = slot, .extent = current };
}


/*
    insure_fit -- validates that the number of slots at start are in range
    of current extent

    effects:

    expands shared memory object if slot range at start location does not fit,
    otherwise, returns view with current extent

    returns view_s with view_s.status:

    SH_OK           slot is in current extent
    SH_ERR_NOMEM    not enough memory to map slot into extent
*/
static inline view_s insure_fit(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long start,         // starting slot
    long slots          // slot count

)   {

    assert(base != NULL);
    assert(start >= BASE);
    assert(slots > 0);

    view_s view = { .status = SH_OK, .slot = 0, .extent = base->current };
    long end = start + slots;

    while ( end >= view.extent->slots ) {

        // only what is missing: to ask for all of the slots would refuse,
        // near a size limit, a request that fits
        view = expand( (shr_base_s*) base, view.extent, end + 1 - view.extent->slots );

        if ( view.status != SH_OK ) {

            return view;
        }
    }

    view.extent = base->current;
    view.slot = start;
    return view;
}


/*
    set_flag -- set indicator bits in flag slot to true

    effect:

    loops until all indicator bits are set to true in array[FLAGS]

    returns true if able to set, otherwise, false

    Note:  a false return does not mean bits were not set, only that
    the calling process did not set any of them
*/
extern bool set_flag(

    long *array,
    long indicator

)   {

    assert(array != NULL);
    assert(indicator != 0);

    long prev = array[ FLAGS ];

    while ( ( prev & indicator ) != indicator ) {

        if ( CAS( &array[ FLAGS ], &prev, prev | indicator ) ) {

            return true;
        }

        SPIN_PAUSE();
        prev = array[ FLAGS ];
    }

    return false;
}


/*
    clear_flag -- clears indicator bits in flag slot to false

    effect:

    loops until indicator bits are set to false in array[FLAGS]

    returns true if able to clear, otherwise, false

    Note:  a false return does not mean bit was not cleared, only that
    the calling process was not the one to clear it
*/
extern bool clear_flag(

    long *array,
    long indicator

)   {

    assert(array != NULL);
    assert(indicator != 0);

    long mask = ~indicator;
    long prev = array[ FLAGS ];

    while ( prev & indicator ) {

        if ( CAS( &array[ FLAGS ], &prev, prev & mask ) ) {

            return true;
        }

        SPIN_PAUSE();
        prev = array[ FLAGS ];
    }

    return false;
}


/*
    update_buffer_size -- attempts to store the largest buffer size
    in shared memory
*/
extern void update_buffer_size(

    long *array,    // pointer to array -- not NUL
    long space,     // slots used for data
    long vec_sz     // size needed for vectors

)   {

    long total = space << SZ_SHIFT;
    total += vec_sz;
    long buff_sz = array[ BUFFER ];

    while ( total > buff_sz ) {

        if ( CAS( &array[ BUFFER ], &buff_sz, total ) ) {

            break;
        }

        SPIN_PAUSE();
        buff_sz = array[ BUFFER ];
    }
}


/*
    add_end -- lock-free append memory to end of linked list

    effect:

    memory at slot is appended to last item in list and the tail
    reference is also updated to point to newly added item

*/
extern void add_end(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slot,          // slot reference
    long tail           // tail slot of list

)   {

    atomictype * volatile array = (atomictype*) base->current->array;
    long gen = AFA( &array[ ID_CNTR ], 1 );
    array[ slot ] = slot;
    array[ slot + 1 ] = gen;
    DWORD next_after = { .low = slot, .high = gen };

    while( true ) {

        DWORD tail_before = *( (DWORD *) &array[ tail ] );
        long next = tail_before.low;
        view_s view = insure_in_range( base, next );
        array = (atomictype *) view.extent->array;

        if ( tail_before.low == array[ next ] ) {

            if ( DWCAS( (DWORD*) &array[ next ], &tail_before, next_after ) ) {

                (void) DWCAS( (DWORD*) &array[ tail ], &tail_before, next_after );
                return;
            }

        } else {

            /*
             * Slot first, then its number at least as new. One plain load of
             * both is two loads on ARM before ARMv8.4: the tail could get the
             * new slot with the old number, which no DWCAS on the tail or on
             * that node expects, and every later add_end would spin for ever
             * (spec/node_lists_wm.qnt, nlw_help_before).
             */
            DWORD tail_after;
            tail_after.low = ALOAD( &array[ next ] );
            tail_after.high = ALOAD( &array[ next + 1 ] );
            (void) DWCAS( (DWORD*) &array[ tail ], &tail_before, tail_after );
        }

        SPIN_PAUSE();
    }
}


/*
    remove_front -- lock-free remove memory from front of linked list

    effect:

    memory at ref slot is removed from front of list with first two slots
    of memory zeroed out, otherwise, no change to memory

    returns slot of memory being returned if successful, otherwise, 0

*/
extern long remove_front(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long ref,           // expected slot number
    long gen,           // generation count
    long head,          // head slot of list
    long tail           // tail slot of list

)   {

    assert(base != NULL);

    long *array = base->current->array;
    DWORD before;
    DWORD after;

    /*
     * The last node of a list must never be removed, and neither may the node
     * the tail still points at. Two things make that hold on a CPU that can
     * satisfy independent loads out of order (ARM):
     *
     * ORDER_READS() makes the tail read below at least as new as the head
     * read that produced ref, so the comparison cannot pass on an older tail
     * that has since been overtaken.
     *
     * The self-pointer test covers the next pointer, which may itself be read
     * stale: a node pointing to itself is, or recently was, the last node.
     */
    ORDER_READS();

    if ( ref >= BASE && ref != ( (atomictype*) array )[ tail ] ) {

        view_s view = insure_in_range( base, ref );
        array = view.extent->array;
        after.low = array[ ref ];

        if ( after.low == (ulong) ref ) {

            return 0;

        }

        before.high = gen;
        after.high = before.high + 1;
        before.low = (ulong) ref;

        if ( DWCAS( (DWORD*) &array[ head ], &before, after ) ) {

            memset( (void*) &array[ ref ], 0, 2 << SZ_SHIFT );
            return ref;
        }
    }

    return 0;
}


/*
    alloc_new_data -- allocates the number of required slots by advancing the
    data allocaction counter from previously unused space in share memory

    returns view_s where view_s.slot will contain slot index to start of
    memory if successful, otherwise, slot will be 0
*/
extern view_s alloc_new_data(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slots          // number of slots to allocate

)   {

    long *array = base->current->array;
    long node_alloc = array[ DATA_ALLOC ];
    long alloc_end = node_alloc + slots;
    view_s view = insure_fit( base, node_alloc, slots );
    if ( view.status != SH_OK ) {

        return view;
    }

    array = view.extent->array;

    while ( view.status == SH_OK && alloc_end < array[ SIZE ] ) {

        if ( CAS( &array[ DATA_ALLOC ], &node_alloc, alloc_end ) ) {

            view.slot = node_alloc;
            array[ node_alloc ] = slots;
            return view;
        }

        SPIN_PAUSE();
        view.extent = base->current;
        array = view.extent->array;
        node_alloc = array[ DATA_ALLOC ];
        alloc_end = node_alloc + slots;
        view = insure_fit( base, node_alloc, slots );
        array = view.extent->array;
    }

    return (view_s) { .status = SH_ERR_NOMEM };
}


/*
    realloc_pooled_mem -- attempt to allocate previously freed slots
*/
extern view_s realloc_pooled_mem(

    shr_base_s *base,           // pointer to base struct -- not NULL
    long slot_count,            // size as number of slots
    long head,                  // list head slot
    long head_counter,          // list head counter slot
    long tail                   // list tail slot

)   {

    view_s view = { .status = SH_OK, .extent = base->current, .slot = 0 };
    long *array = view.extent->array;

    // attempt to remove from free index node list
    long gen = array[ head_counter ];
    long node_alloc = array[ head ];

    while ( node_alloc != array[ tail ] ) {

        node_alloc = remove_front( base, node_alloc, gen, head, tail );

        if ( node_alloc > 0 ) {

            view = insure_fit( base, node_alloc, slot_count );
            array = view.extent->array;

            if ( view.slot != 0 ) {

                memset( &array[ node_alloc ], 0, slot_count << SZ_SHIFT );
            }

            break;
        }

        gen = array[ head_counter ];
        node_alloc = array[ head ];
    }

    return view;
}


/*
    alloc_idx_slots -- allocate idx node slots
*/
extern view_s alloc_idx_slots(

    shr_base_s *base    // pointer to base struct -- not NULL

)   {

    // attempt to remove from free index node list
    view_s view = realloc_pooled_mem( base, IDX_SIZE, FREE_HEAD, FREE_HD_CNT, FREE_TAIL );
    if ( view.slot != 0 ) {

        return view;
    }

    // attempt to allocate new node from current extent
    view = alloc_new_data( base, IDX_SIZE );
    return view;
}


/*
    free_data_slots -- returns a block to the free list of its size

    The caller may know the block only by its slot, and never have read it: a
    map that evicts from a full bucket takes the slot from the entry word
    (evict_oldest). Another process may have allocated it after this one last
    mapped the object, so it must be mapped before its size is read.

    returns SH_OK, or SH_ERR_NOMEM if the block cannot be mapped; it is then
    not freed
*/
extern sh_status_e free_data_slots(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slot           // start of slot range

)   {

    // blocks are aligned for a DWCAS, so the second slot, which the free list
    // uses too, is in the extent if the first is
    view_s view = insure_in_range( base, slot );
    if ( view.status != SH_OK ) {

        return view.status;
    }

    long *array = view.extent->array;
    long count = array[ slot ];
    long index = __builtin_ctzl( count ) - 2;
    long bucket = MEM_BKT_START + ( index * 2 );

    DWORD after = { .low = slot };

    while (true) {

        // point current memory at next allocation
        array[ slot + 1 ] = array[ bucket + 1 ];
        array[ slot ] = array[ bucket ];
        // init next bucket value
        after.high = array[ slot + 1 ] + 1;

        if ( DWCAS( (DWORD*) &array[ bucket ], (DWORD*) &array[ slot ], after ) ) {

            break; // push down stack succeeded

        }

        SPIN_PAUSE();
    }

    return SH_OK;
}


/*
     find_first_fit -- scan memory buckets starting with bucket that matches
     desired size 
     
     returns the bucket slot that matches first fit, otherwise 0 
*/
static long find_first_fit(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long count          // number of slots to return

)   {

    if (count < 4) {

        return 0;
    }

    long index = __builtin_ctzl( count ) - 2;
    
    for ( int retries = 3; retries && index < MEM_SLOTS; retries--, index++ ) {

        long bucket = MEM_BKT_START + ( 2 * index );
        
        if ( base->current->array[ bucket ] != 0 ) {

            return bucket;
        }
    }

    return 0;
}


/*
    lookup_freed_data -- looks for bucket that has first available
    allocation that is larger than requested numbers slots and
    attempts to allocate from leaf

    returns index slot of allocated memory, otherwise, 0
*/
static long lookup_freed_data(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slots          // number of slots to allocate

)   {

    DWORD before;
    DWORD after;

    long bucket = find_first_fit( base, slots );
    if ( bucket == 0 ) {

        return 0;
    }

    long *array = base->current->array;

    while (true) {

        before.low = array[ bucket ];
        before.high = array[ bucket + 1 ];

        if ( before.low == 0 ) {

            return 0;
        }

        /*
         * The next block must be read at least as new as both words of the
         * head. Its address depends on before.low, which orders it after the
         * top, but nothing orders it after the counter. On ARM the top can
         * come from an older head than the counter: if the block was popped
         * and pushed back meanwhile, the next it had then is read, and the
         * DWCAS, finding the top and counter it expects, puts that stale next
         * at the head, a block in use (spec/shared_skiplist_wm_pool.qnt:
         * wsl_pool_p_pool fails, wsl_pool_or passes).
         */
        ORDER_READS();

        view_s view = insure_in_range( base, before.low );
        array = view.extent->array;
        after.low = array[ before.low ];
        after.high = before.high + 1;

        if ( DWCAS( (DWORD*) &array[ bucket ], &before, after ) ) {

            break;

        }

        SPIN_PAUSE();
    }

    array[ before.low ] =  1L << ( ( ( bucket - MEM_BKT_START ) >> 1 ) + 2 );
    return before.low;
}


/*
    realloc_data_slots -- reallocate previously released memory slots
    that are at least as large as the requested number of slots

    returns view_s where view_s.slot will contain slot index to start of
    memory if successful, otherwise, slot will be 0
*/
static view_s realloc_data_slots(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slots          // number of slots to allocate

)   {

    view_s view = { .status = SH_OK, .extent = base->current, .slot = 0 };
    long *array = view.extent->array;

    long alloc_end = lookup_freed_data( base, slots );

    if ( alloc_end > 0 ) {

        view = insure_fit( base, alloc_end, slots );
        array = view.extent->array;

        if ( view.slot != 0 ) {

            memset( &array[ alloc_end + 1 ], 0, ( slots - 1 ) << SZ_SHIFT );
        }
    }

    return view;
}


/*
    alloc_data_slots -- attempts to allocate previously freed memory before
    allocating out of previously unallocated space

    returns view_s where view_s.slot will contain slot index to start of
    memory if successful, otherwise, slot will be 0
*/
/*
    pop_freed_class -- takes one block from the free list of a size class

    returns slot of block, or 0 if the list is empty
*/
static long pop_freed_class(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long index          // size class, blocks of ( 4 << index ) slots

)   {

    long bucket = MEM_BKT_START + ( 2 * index );
    long *array = base->current->array;
    DWORD before;
    DWORD after;

    while ( true ) {

        before.low = array[ bucket ];
        before.high = array[ bucket + 1 ];
        if ( before.low == 0 ) {

            return 0;
        }

        ORDER_READS();      // see lookup_freed_data

        view_s view = insure_in_range( base, before.low );
        array = view.extent->array;
        after.low = array[ before.low ];
        after.high = before.high + 1;
        if ( DWCAS( (DWORD*) &array[ bucket ], &before, after ) ) {

            break;
        }

        SPIN_PAUSE();
    }

    return before.low;
}


// rounds a request up to the size of the class that holds it
static long class_size(

    long slots

)   {

    if ( slots < 4 ) {

        return 4;
    }

    if ( __builtin_popcountl( slots ) > 1 ) {

        return 1L << ( LONG_BIT - __builtin_clzl( slots ) );
    }

    return slots;
}


/*
    reuse_data_slots -- makes a block the caller owns fit a new request

    The block must be allocated, with its size still in its first slot, and
    at least as large as the request.  If it is larger it is split, and the
    parts not needed are returned to the free lists of their own sizes.
    Blocks are never merged again.

    returns view with slot of zeroed block; on error the block has been freed
*/
extern view_s reuse_data_slots(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slot,          // block owned by caller
    long slots          // number of slots needed

)   {

    slots = class_size( slots );

    view_s view = insure_in_range( base, slot );
    if ( view.status != SH_OK ) {

        return (view_s) { .status = SH_ERR_NOMEM };
    }

    long size = view.extent->array[ slot ];
    view = insure_in_range( base, slot + size - 1 );
    if ( view.status != SH_OK || size < slots ) {

        ( void ) free_data_slots( base, slot );
        return (view_s) { .status = SH_ERR_NOMEM };
    }

    // return the upper half until what is left is the size wanted
    while ( size > slots ) {

        size >>= 1;
        view.extent->array[ slot + size ] = size;
        ( void ) free_data_slots( base, slot + size );
    }

    view = insure_in_range( base, slot + size - 1 );
    long *array = view.extent->array;
    array[ slot ] = size;
    memset( &array[ slot + 1 ], 0, ( size - 1 ) << SZ_SHIFT );
    view.slot = slot;
    return view;
}


/*
    alloc_exact_data -- allocates a block of exactly the size class needed

    Unlike alloc_data_slots, a freed block of any larger size may be used:
    it is split, and the parts not needed are returned to the free lists of
    their own sizes.  Blocks are never merged again.

    returns view with slot of zeroed block, or slot 0 if none is available
*/
extern view_s alloc_exact_data(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slots          // number of slots to allocate

)   {

    slots = class_size( slots );

    for ( long index = __builtin_ctzl( slots ) - 2; index < MEM_SLOTS; index++ ) {

        long slot = pop_freed_class( base, index );
        if ( slot == 0 ) {

            continue;
        }

        // the free list link overwrote the block's size
        view_s view = insure_in_range( base, slot );
        view.extent->array[ slot ] = 4L << index;

        return reuse_data_slots( base, slot, slots );
    }

    return alloc_new_data( base, slots );
}


extern view_s alloc_data_slots(

    shr_base_s *base,   // pointer to base struct -- not NULL
    long slots          // number of slots to allocate

)   {

    // check to see if power of 2 to reduce fragmentation
    if ( __builtin_popcountl( slots ) > 1 ) {

        // round up to next power of 2
        slots = 1L << (LONG_BIT - __builtin_clzl( slots ) );
    }

    view_s view = realloc_data_slots( base, slots );
    if ( view.slot != 0 ) {

        return view;
    }

    view = alloc_new_data( base, slots );
    return view;
}


extern void release_prev_extents(

    shr_base_s *base    // pointer to base struct -- not NULL

)   {

    /*
     * Only one thread per handle may release at a time, and base->prev must be
     * read after that is established. Otherwise a second thread can hold a
     * stale head that the first thread frees, and then read head->next from
     * freed memory once the first thread has left and accessors drops to 1.
     */
    long idle = 0;
    if ( !CAS( &base->releasing, &idle, 1 ) ) {

        return;

    }

    extent_s *head = base->prev;

    while ( head != base->current ) {

        /*
         * Order the reads of accessors and head->next after the read of
         * base->current. Without it, on ARM, head->next can still read NULL
         * after base->current has moved on, and the CAS below sets
         * base->prev to NULL; and accessors can be read before a guarding
         * thread's increment (spec/extent_wm.qnt, ewm_2thread_small_*).
         */
        ORDER_READS();

        if ( base->accessors > 1 ) {

            break;

        }

        extent_s *next = head->next;
        if ( !CAS( (long*) &base->prev, (long*) &head, (long) next ) ) {

            break;

        }

        munmap( head->array, head->size );
        free( head );
        head = next;
    }

    long busy = 1;
    CAS( &base->releasing, &busy, 0 );
}


extern sh_status_e perform_name_validations(

    char const * const name,        // name string of shared memory file
    size_t *size                    // pointer to size field -- possibly NULL

)   {

    sh_status_e status = validate_name( name );
    if ( status ) {

        return status;
    }

    return validate_existence( name, size );
}


extern sh_status_e release_mapped_memory(

    shr_base_s **base       // address of base struct pointer-- not NULL

)   {

    if ( (*base)->current ) {

        if ( (*base)->current->array ) {

            munmap( (*base)->current->array, (*base)->current->size );
        }

        free( (*base)->current );
    }

    if ( (*base)->fd >= 0 ) {

        close( (*base)->fd );
    }

    if ( (*base)->name ) {

        int rc = shm_unlink( (*base)->name );
        free( (*base)->name );

        if ( rc < 0 ) {

            return SH_ERR_SYS;
        }
    }

    return SH_OK;
}


/*
    abandon_open -- releases all that a failed open holds

    Whatever has not been acquired must be NULL, or -1 for the descriptor.

    returns the status for the errno value of the failure
*/
static sh_status_e abandon_open(

    shr_base_s **base,          // address of base struct pointer-- not NULL
    int err                     // errno value, saved before any other call

)   {

    close_base( *base );
    free( *base );
    *base = NULL;
    return convert_to_status( err );
}


/*
    map_shared_memory -- opens and maps an existing shared memory object

    effects:

    on error, everything the handle holds is released, the handle included,
    and *base will be NULL
*/
extern sh_status_e map_shared_memory(

    shr_base_s **base,          // address of base struct pointer-- not NULL
    char const * const name,    // name as null terminated string -- not NULL
    size_t size                 // size of shared memory

) {

    (*base)->fd = -1;
    (*base)->prot = PROT_READ | PROT_WRITE;
    (*base)->flags = MAP_SHARED;

    (*base)->name = strdup( name );
    if ( (*base)->name == NULL ) {

        return abandon_open( base, ENOMEM );
    }

    (*base)->fd = shm_open( (*base)->name, O_RDWR, FILE_MODE );
    if ( (*base)->fd < 0 ) {

        return abandon_open( base, errno );
    }

    while ( true ) {

        (*base)->current->array = mmap( 0, size, (*base)->prot, (*base)->flags,
                                        (*base)->fd, 0 );

        if ( (*base)->current->array == (void*) -1 ) {

            int err = errno;
            (*base)->current->array = NULL;     // nothing to unmap
            return abandon_open( base, err );
        }

        if ( size == (*base)->current->array[ SIZE ] << SZ_SHIFT ) {

            break;
        }

        size_t alt_size = (*base)->current->array[ SIZE ] << SZ_SHIFT;
        munmap( (*base)->current->array, size );
        size = alt_size;
    }

    (*base)->current->size = size;
    (*base)->current->slots = size >> SZ_SHIFT;
    return SH_OK;
}


extern void close_base(

    shr_base_s *base    // pointer to base struct -- not NULL

)   {

    release_prev_extents( base );

    if ( base->current ) {

        if ( base->current->array ) {

            munmap(base->current->array, base->current->size);
        }

        free( base->current );
    }

    if ( base->fd >= 0 ) {

        close( base->fd );
    }

    if ( base->name ){

        free(base->name);
    }
}

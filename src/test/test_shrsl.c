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

#include <assert.h>
#include <fcntl.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include "shared_int.h"
#include <shared_skiplist.h>
#include <stdio.h>


#define NAME "testsl"


// a key whose memcmp order is its numeric order, behind a common prefix
static size_t make_key(

    uint8_t *key,
    long n

)   {

    return (size_t) sprintf( (char*) key, "commonprefix-%08ld", n );
}


static void test_create_error_paths( void ) {

    sh_status_e status;
    shr_sl_s *sl = NULL;

    shm_unlink( NAME );
    status = shr_sl_create( NULL, NAME, 0, SL_FAIL_WHEN_FULL );
    assert( status == SH_ERR_ARG );
    status = shr_sl_create( &sl, NULL, 0, SL_FAIL_WHEN_FULL );
    assert( status == SH_ERR_ARG );
    assert( sl == NULL );
    status = shr_sl_create( &sl, NAME, 1000, SL_FAIL_WHEN_FULL );
    assert( status == SH_ERR_ARG );
    status = shr_sl_create( &sl, NAME, 0, (sl_full_e) 7 );
    assert( status == SH_ERR_ARG );
    status = shr_sl_create( &sl, "/fake/testsl", 0, SL_FAIL_WHEN_FULL );
    assert( status == SH_ERR_PATH );
    assert( sl == NULL );
    int fd = shm_open( "/test",  O_RDWR | O_CREAT, FILE_MODE );
    assert( fd > 0 );
    status = shr_sl_create( &sl, "/test", 0, SL_FAIL_WHEN_FULL );
    assert( status == SH_ERR_EXIST );
    assert( sl == NULL );
    assert( shm_unlink( "/test" ) == 0 );
    close( fd );
}


static void test_create_open_close( void ) {

    sh_status_e status;
    shr_sl_s *sl = NULL;
    shr_sl_s *sl2 = NULL;

    shm_unlink( NAME );
    assert( !shr_sl_is_valid( NAME ) );
    status = shr_sl_create( &sl, NAME, 0, SL_EVICT_HIGH );
    assert( status == SH_OK );
    assert( sl != NULL );
    assert( shr_sl_is_valid( NAME ) );
    assert( shr_sl_when_full( sl ) == SL_EVICT_HIGH );
    status = shr_sl_create( &sl2, NAME, 0, SL_EVICT_HIGH );
    assert( status == SH_ERR_EXIST );

    assert( shr_sl_close( NULL ) == SH_ERR_ARG );
    assert( shr_sl_close( &sl2 ) == SH_ERR_ARG );
    assert( shr_sl_open( NULL, NAME ) == SH_ERR_ARG );
    assert( shr_sl_open( &sl2, NULL ) == SH_ERR_ARG );
    assert( shr_sl_open( &sl2, "badsl" ) == SH_ERR_EXIST );
    status = shr_sl_open( &sl2, NAME );
    assert( status == SH_OK );
    assert( shr_sl_when_full( sl2 ) == SL_EVICT_HIGH );

    // what one handle stores the other sees
    uint8_t key[] = "key";
    long value = 42;
    assert( shr_sl_add( sl, key, 3, &value, sizeof(value) ) == SH_OK );
    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item = shr_sl_get( sl2, key, 3, &buffer, &size );
    assert( item.status == SH_OK );
    assert( item.vlength == sizeof(long) );
    assert( *(long*) item.value == 42 );
    free( buffer );

    assert( shr_sl_close( &sl2 ) == SH_OK );
    assert( sl2 == NULL );
    assert( shr_sl_destroy( &sl ) == SH_OK );
    assert( sl == NULL );
    assert( shr_sl_destroy( &sl ) == SH_ERR_ARG );
    assert( !shr_sl_is_valid( NAME ) );

    // an object with another tag is not a skiplist
    assert( shr_sl_create( &sl, NAME, 0, SL_FAIL_WHEN_FULL ) == SH_OK );
    int fd = shm_open( NAME, O_RDWR, FILE_MODE );
    assert( fd > 0 );
    long *array = mmap( 0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0 );
    assert( array != (void*) -1 );
    memcpy( &array[ OBJ ], "shmp", 4 );
    assert( !shr_sl_is_valid( NAME ) );
    assert( shr_sl_open( &sl2, NAME ) == SH_ERR_STATE );
    assert( sl2 == NULL );
    memcpy( &array[ OBJ ], "shsl", 4 );
    assert( shr_sl_is_valid( NAME ) );
    munmap( array, 4096 );
    close( fd );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


static void test_add_get_put_remove( void ) {

    shr_sl_s *sl = NULL;
    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item;

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 0, SL_FAIL_WHEN_FULL ) == SH_OK );

    // argument errors
    uint8_t key[] = "alpha";
    char v1[] = "first";
    char v2[] = "a longer second value, longer than the first";
    assert( shr_sl_add( NULL, key, 5, v1, 5 ) == SH_ERR_ARG );
    assert( shr_sl_add( sl, NULL, 5, v1, 5 ) == SH_ERR_ARG );
    assert( shr_sl_add( sl, key, 0, v1, 5 ) == SH_ERR_ARG );
    assert( shr_sl_add( sl, key, 5, NULL, 5 ) == SH_ERR_ARG );
    assert( shr_sl_add( sl, key, 5, v1, 0 ) == SH_ERR_ARG );
    assert( shr_sl_get( sl, key, 5, NULL, &size ).status == SH_ERR_ARG );
    assert( shr_sl_get( sl, key, 5, &buffer, NULL ).status == SH_ERR_ARG );

    // absent
    assert( shr_sl_count( sl ) == 0 );
    assert( shr_sl_get( sl, key, 5, &buffer, &size ).status == SH_ERR_NO_MATCH );
    assert( shr_sl_remove( sl, key, 5, &buffer, &size ).status == SH_ERR_NO_MATCH );

    // add, then add again
    assert( shr_sl_add( sl, key, 5, v1, sizeof(v1) ) == SH_OK );
    assert( shr_sl_count( sl ) == 1 );
    assert( shr_sl_add( sl, key, 5, v2, sizeof(v2) ) == SH_ERR_CONFLICT );
    item = shr_sl_get( sl, key, 5, &buffer, &size );
    assert( item.status == SH_OK );
    assert( item.vlength == sizeof(v1) );
    assert( strcmp( item.value, v1 ) == 0 );
    long token = item.token;

    // a prefix of the key, and a key it is a prefix of, are other keys
    assert( shr_sl_get( sl, key, 4, &buffer, &size ).status == SH_ERR_NO_MATCH );
    uint8_t longer[] = "alphabet";
    assert( shr_sl_get( sl, longer, 8, &buffer, &size ).status == SH_ERR_NO_MATCH );

    // put replaces, with a new token
    assert( shr_sl_put( NULL, key, 5, v2, sizeof(v2), &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_sl_put( sl, key, 5, v2, sizeof(v2), NULL, &size ).status == SH_ERR_ARG );
    item = shr_sl_put( sl, key, 5, v2, sizeof(v2), &buffer, &size );
    assert( item.status == SH_OK );
    assert( item.value != NULL && strcmp( item.value, v1 ) == 0 );     // the value replaced
    assert( item.token == token );
    assert( shr_sl_count( sl ) == 1 );
    item = shr_sl_get( sl, key, 5, &buffer, &size );
    assert( item.status == SH_OK );
    assert( item.vlength == sizeof(v2) );
    assert( strcmp( item.value, v2 ) == 0 );
    assert( item.token != token );

    // put of an absent key adds it
    item = shr_sl_put( sl, longer, 8, v1, sizeof(v1), &buffer, &size );
    assert( item.status == SH_OK );
    assert( item.value == NULL );       // inserted
    assert( shr_sl_count( sl ) == 2 );

    // remove returns the value
    item = shr_sl_remove( sl, key, 5, &buffer, &size );
    assert( item.status == SH_OK );
    assert( strcmp( item.value, v2 ) == 0 );
    assert( shr_sl_count( sl ) == 1 );
    assert( shr_sl_get( sl, key, 5, &buffer, &size ).status == SH_ERR_NO_MATCH );
    assert( shr_sl_remove( sl, key, 5, &buffer, &size ).status == SH_ERR_NO_MATCH );
    item = shr_sl_get( sl, longer, 8, &buffer, &size );
    assert( item.status == SH_OK );
    assert( strcmp( item.value, v1 ) == 0 );

    // and it can be added again
    assert( shr_sl_add( sl, key, 5, v1, sizeof(v1) ) == SH_OK );
    item = shr_sl_get( sl, key, 5, &buffer, &size );
    assert( item.status == SH_OK );
    assert( strcmp( item.value, v1 ) == 0 );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


static void test_order( void ) {

    shr_sl_s *sl = NULL;
    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item;
    uint8_t key[ 64 ];
    enum { N = 5000 };

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 0, SL_FAIL_WHEN_FULL ) == SH_OK );

    // empty
    assert( shr_sl_next( sl, NULL, 0, 0, &buffer, &size ).status == SH_ERR_EMPTY );
    assert( shr_sl_pop( sl, SL_LOW, &buffer, &size ).status == SH_ERR_EMPTY );
    assert( shr_sl_pop( sl, SL_HIGH, &buffer, &size ).status == SH_ERR_EMPTY );
    assert( shr_sl_next( sl, NULL, 3, 0, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_sl_next( sl, key, 0, 0, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_sl_next( sl, NULL, 0, 8, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_sl_pop( sl, (sl_end_e) 2, &buffer, &size ).status == SH_ERR_ARG );

    // add in a scrambled order: every key shares its first 8 bytes
    for ( long i = 0; i < N; i++ ) {

        long n = ( i * 7919 ) % N;
        size_t klen = make_key( key, n );
        assert( shr_sl_add( sl, key, klen, &n, sizeof(n) ) == SH_OK );
    }

    assert( shr_sl_count( sl ) == N );

    // walk them in order
    long expect = 0;
    item = shr_sl_next( sl, NULL, 0, 0, &buffer, &size );
    while ( item.status == SH_OK ) {

        size_t klen = make_key( key, expect );
        assert( item.klength == klen );
        assert( memcmp( item.key, key, klen ) == 0 );
        assert( *(long*) item.value == expect );
        expect++;
        item = shr_sl_next( sl, item.key, item.klength, 0, &buffer, &size );
    }

    assert( item.status == SH_ERR_EMPTY );
    assert( expect == N );

    // inclusive, keys only, and a start key that is not present
    size_t klen = make_key( key, 10 );
    item = shr_sl_next( sl, key, klen, SL_INCLUSIVE | SL_KEYS_ONLY, &buffer, &size );
    assert( item.status == SH_OK );
    assert( item.value == NULL );
    assert( item.vlength == sizeof(long) );
    assert( memcmp( item.key, key, klen ) == 0 );
    key[ klen ] = 'x';
    item = shr_sl_next( sl, key, klen + 1, SL_INCLUSIVE, &buffer, &size );
    assert( item.status == SH_OK );
    assert( *(long*) item.value == 11 );

    // remove the odd keys, then walk again
    for ( long n = 1; n < N; n += 2 ) {

        klen = make_key( key, n );
        item = shr_sl_remove( sl, key, klen, &buffer, &size );
        assert( item.status == SH_OK );
        assert( *(long*) item.value == n );
    }

    assert( shr_sl_count( sl ) == N / 2 );
    expect = 0;
    item = shr_sl_next( sl, NULL, 0, 0, &buffer, &size );
    while ( item.status == SH_OK ) {

        assert( *(long*) item.value == expect );
        expect += 2;
        item = shr_sl_next( sl, item.key, item.klength, 0, &buffer, &size );
    }

    assert( expect == N );

    // pop from both ends
    item = shr_sl_pop( sl, SL_LOW, &buffer, &size );
    assert( item.status == SH_OK );
    assert( *(long*) item.value == 0 );
    klen = make_key( key, 0 );
    assert( item.klength == klen && memcmp( item.key, key, klen ) == 0 );
    item = shr_sl_pop( sl, SL_HIGH, &buffer, &size );
    assert( item.status == SH_OK );
    assert( *(long*) item.value == N - 2 );
    assert( shr_sl_count( sl ) == N / 2 - 2 );

    // pop the rest from the low end, in order
    expect = 2;
    while ( ( item = shr_sl_pop( sl, SL_LOW, &buffer, &size ) ).status == SH_OK ) {

        assert( *(long*) item.value == expect );
        expect += 2;
    }

    assert( item.status == SH_ERR_EMPTY );
    assert( expect == N - 2 );
    assert( shr_sl_count( sl ) == 0 );

    // nodes and pairs freed are used again
    for ( long n = 0; n < N; n++ ) {

        klen = make_key( key, n );
        assert( shr_sl_put( sl, key, klen, &n, sizeof(n), &buffer, &size ).status == SH_OK );
    }

    assert( shr_sl_count( sl ) == N );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


// short keys, ordered by memcmp then length
static void test_short_keys( void ) {

    shr_sl_s *sl = NULL;
    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item;

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 0, SL_FAIL_WHEN_FULL ) == SH_OK );

    struct { const char *k; size_t len; } keys[] = {
        { "b", 1 }, { "a\0", 2 }, { "ab", 2 }, { "a", 1 }, { "\xff", 1 }, { "\0", 1 },
        { "abcdefgh", 8 }, { "abcdefg", 7 }, { "abcdefgh\0", 9 }, { "abcdefghi", 9 },
    };
    // in order: "\0", "a", "a\0", "ab", "abcdefg", "abcdefgh", "abcdefgh\0", "abcdefghi", "b", "\xff"
    int order[] = { 5, 3, 1, 2, 7, 6, 8, 9, 0, 4 };
    int n = sizeof(keys) / sizeof(keys[ 0 ]);

    for ( int i = 0; i < n; i++ ) {

        assert( shr_sl_add( sl, (uint8_t*) keys[ i ].k, keys[ i ].len, &i, sizeof(i) ) == SH_OK );
    }

    int at = 0;
    item = shr_sl_next( sl, NULL, 0, 0, &buffer, &size );
    while ( item.status == SH_OK ) {

        assert( *(int*) item.value == order[ at ] );
        at++;
        item = shr_sl_next( sl, item.key, item.klength, 0, &buffer, &size );
    }

    assert( at == n );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


static void test_fail_when_full( void ) {

    shr_sl_s *sl = NULL;
    void *buffer = NULL;
    size_t size = 0;
    uint8_t key[ 64 ];
    char value[ 100 ] = { 0 };

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 65536, SL_FAIL_WHEN_FULL ) == SH_OK );

    long n = 0;
    sh_status_e status;
    while ( ( status = shr_sl_add( sl, key, make_key( key, n ), value, sizeof(value) ) ) == SH_OK ) {

        n++;
    }

    assert( status == SH_ERR_NOMEM );
    assert( n > 100 );
    assert( shr_sl_count( sl ) == n );

    // every key is still there
    for ( long i = 0; i < n; i++ ) {

        assert( shr_sl_get( sl, key, make_key( key, i ), &buffer, &size ).status == SH_OK );
    }

    // a remove makes room for one more of the same size
    assert( shr_sl_remove( sl, key, make_key( key, 0 ), &buffer, &size ).status == SH_OK );
    assert( shr_sl_add( sl, key, make_key( key, n ), value, sizeof(value) ) == SH_OK );
    assert( shr_sl_count( sl ) == n );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


static void test_eviction( sl_full_e mode ) {

    shr_sl_s *sl = NULL;
    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item;
    uint8_t key[ 64 ];
    char value[ 100 ] = { 0 };
    enum { N = 5000 };

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 65536, mode ) == SH_OK );

    // keys arrive from the end that is kept toward the end that is evicted,
    // so each new key is admitted
    for ( long i = 0; i < N; i++ ) {

        long n = ( mode == SL_EVICT_LOW ) ? i : N - 1 - i;
        memcpy( value, &n, sizeof(n) );
        sh_status_e status = shr_sl_add( sl, key, make_key( key, n ), value, sizeof(value) );
        assert( status == SH_OK );
    }

    long count = shr_sl_count( sl );
    assert( count > 100 && count < N );

    // what is left is the count best keys, in order
    long expect = ( mode == SL_EVICT_LOW ) ? N - count : 0;
    long seen = 0;
    item = shr_sl_next( sl, NULL, 0, 0, &buffer, &size );
    while ( item.status == SH_OK ) {

        assert( *(long*) item.value == expect );
        expect++;
        seen++;
        item = shr_sl_next( sl, item.key, item.klength, 0, &buffer, &size );
    }

    assert( seen == count );

    // a key worse than every key present is refused (E3)
    long worse = ( mode == SL_EVICT_LOW ) ? 0 : N;
    assert( shr_sl_add( sl, key, make_key( key, worse ), value, sizeof(value) ) == SH_ERR_LIMIT );
    assert( shr_sl_get( sl, key, make_key( key, worse ), &buffer, &size ).status == SH_ERR_NO_MATCH );

    // a better one evicts the worst present
    long better = ( mode == SL_EVICT_LOW ) ? N : -1;
    long gone = ( mode == SL_EVICT_LOW ) ? N - count : count - 1;
    assert( shr_sl_add( sl, key, make_key( key, better ), value, sizeof(value) ) == SH_OK );
    assert( shr_sl_get( sl, key, make_key( key, better ), &buffer, &size ).status == SH_OK );
    assert( shr_sl_get( sl, key, make_key( key, gone ), &buffer, &size ).status == SH_ERR_NO_MATCH );

    // a put of a present key needs a pair, and gets one
    long kept = ( mode == SL_EVICT_LOW ) ? N - 1 : 0;
    assert( shr_sl_put( sl, key, make_key( key, kept ), value, sizeof(value), &buffer, &size ).status == SH_OK );
    assert( shr_sl_get( sl, key, make_key( key, kept ), &buffer, &size ).status == SH_OK );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


static void test_read_only( void ) {

    shr_sl_s *sl = NULL;
    shr_sl_s *ro = NULL;
    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item;
    uint8_t key[] = "key";
    char value[] = "value";

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 0, SL_FAIL_WHEN_FULL ) == SH_OK );
    assert( !shr_sl_is_read_only( sl ) );
    assert( !shr_sl_is_read_only( NULL ) );
    assert( shr_sl_add( sl, key, 3, value, 5 ) == SH_OK );

    assert( shr_sl_open_mode( NULL, NAME, SL_READ_ONLY ) == SH_ERR_ARG );
    assert( shr_sl_open_mode( &ro, NULL, SL_READ_ONLY ) == SH_ERR_ARG );
    assert( shr_sl_open_mode( &ro, NAME, (sl_open_e) 5 ) == SH_ERR_ARG );
    assert( shr_sl_open_mode( &ro, "nosl", SL_READ_ONLY ) == SH_ERR_EXIST );
    assert( shr_sl_open_mode( &ro, NAME, SL_READ_ONLY ) == SH_OK );
    assert( shr_sl_is_read_only( ro ) );

    // every call that changes the skiplist is refused
    assert( shr_sl_add( ro, (uint8_t*) "new", 3, value, 5 ) == SH_ERR_ACCESS );
    assert( shr_sl_put( ro, key, 3, value, 5, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_sl_remove( ro, key, 3, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_sl_pop( ro, SL_LOW, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_sl_pop( ro, SL_HIGH, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_sl_destroy( &ro ) == SH_ERR_ACCESS );
    assert( ro != NULL );
    assert( shr_sl_count( ro ) == 1 );

    // and every read works, and sees what a writable handle does
    item = shr_sl_get( ro, key, 3, &buffer, &size );
    assert( item.status == SH_OK && item.vlength == 5 && memcmp( item.value, value, 5 ) == 0 );
    item = shr_sl_next( ro, NULL, 0, 0, &buffer, &size );
    assert( item.status == SH_OK && item.klength == 3 && memcmp( item.key, key, 3 ) == 0 );
    assert( shr_sl_put( sl, key, 3, "other", 5, &buffer, &size ).status == SH_OK );
    item = shr_sl_get( ro, key, 3, &buffer, &size );
    assert( item.status == SH_OK && memcmp( item.value, "other", 5 ) == 0 );

    assert( shr_sl_close( &ro ) == SH_OK );
    assert( shr_sl_open_mode( &ro, NAME, SL_READ_WRITE ) == SH_OK );
    assert( !shr_sl_is_read_only( ro ) );
    assert( shr_sl_close( &ro ) == SH_OK );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


static bool no_memory = false;

// the linker sends every malloc here (see Makefile)
extern void *__real_malloc( size_t size );
void *__wrap_malloc( size_t size );
void *__wrap_malloc( size_t size ) {

    return no_memory ? NULL : __real_malloc( size );
}


// A pop needs no memory of its own. Up to 0.21.9 one that had none for a copy
// of the key could free its node while other nodes still led to it: later keys
// went into that node, and others were lost.
static void test_pop_without_memory( void ) {

    enum { KEYS = 2000, MORE = 200 };
    shr_sl_s *sl = NULL;
    size_t size = 256;
    void *buffer = malloc( size );
    uint8_t key[ 64 ];

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 0, SL_FAIL_WHEN_FULL ) == SH_OK );
    for ( long i = 0; i < KEYS; i++ ) {

        assert( shr_sl_add( sl, key, make_key( key, i ), "value", 5 ) == SH_OK );
    }

    for ( long i = 0; i < 20; i++ ) {

        no_memory = true;
        sl_item_s low = shr_sl_pop( sl, SL_LOW, &buffer, &size );
        no_memory = false;
        assert( low.status == SH_OK );
        assert( low.klength == make_key( key, i ) && memcmp( low.key, key, low.klength ) == 0 );

        no_memory = true;
        sl_item_s high = shr_sl_pop( sl, SL_HIGH, &buffer, &size );
        no_memory = false;
        assert( high.status == SH_OK );
        assert( high.klength == make_key( key, KEYS - 1 - i ) && memcmp( high.key, key, high.klength ) == 0 );
    }

    for ( long i = KEYS; i < KEYS + MORE; i++ ) {

        assert( shr_sl_add( sl, key, make_key( key, i ), "value", 5 ) == SH_OK );
    }

    long n = 0;
    for ( long i = 0; i < KEYS + MORE; i++ ) {

        bool popped = i < 20 || ( i >= KEYS - 20 && i < KEYS );
        sh_status_e status = shr_sl_get( sl, key, make_key( key, i ), &buffer, &size ).status;
        assert( status == ( popped ? SH_ERR_NO_MATCH : SH_OK ) );
        n += !popped;
    }
    assert( shr_sl_count( sl ) == n );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


// A key may lie in the buffer that the call writes to, as the one that
// shr_sl_next gives does. Up to 0.21.10 a remove then sought the node by what it
// had just copied over the key, and freed it while other nodes still led to it.
static void test_key_in_buffer( void ) {

    enum { KEYS = 500, VALUE = 400 };
    shr_sl_s *sl = NULL;
    uint8_t key[ 64 ];
    uint8_t value[ VALUE ];
    memset( value, '!', sizeof(value) );

    shm_unlink( NAME );
    assert( shr_sl_create( &sl, NAME, 0, SL_FAIL_WHEN_FULL ) == SH_OK );
    for ( long i = 0; i < KEYS; i++ ) {

        // values that fit in the buffer, and some for which it is replaced
        assert( shr_sl_add( sl, key, make_key( key, i ), value, i % 3 ? 24 : VALUE ) == SH_OK );
    }

    for ( long i = 1; i < KEYS; i += 2 ) {

        size_t size = 64;
        void *buffer = malloc( size );
        sl_item_s item = shr_sl_next( sl, key, make_key( key, i ), SL_INCLUSIVE | SL_KEYS_ONLY,
                                      &buffer, &size );
        assert( item.status == SH_OK && item.key == buffer );

        if ( i % 4 == 1 ) {

            item = shr_sl_put( sl, item.key, item.klength, "new", 3, &buffer, &size );
            assert( item.status == SH_OK && item.vlength == ( i % 3 ? 24 : VALUE ) );
            item = shr_sl_next( sl, key, make_key( key, i ), SL_INCLUSIVE | SL_KEYS_ONLY,
                                &buffer, &size );
            item = shr_sl_get( sl, item.key, item.klength, &buffer, &size );
            assert( item.status == SH_OK && item.vlength == 3 );
            item = shr_sl_next( sl, key, make_key( key, i ), SL_INCLUSIVE | SL_KEYS_ONLY,
                                &buffer, &size );
        }

        item = shr_sl_remove( sl, item.key, item.klength, &buffer, &size );
        assert( item.status == SH_OK );
        assert( shr_sl_get( sl, key, make_key( key, i ), &buffer, &size ).status == SH_ERR_NO_MATCH );
        free( buffer );
    }

    // nodes used again, and a walk that must meet every key once, in order
    for ( long i = KEYS; i < KEYS + KEYS / 2; i++ ) {

        assert( shr_sl_add( sl, key, make_key( key, i ), "value", 5 ) == SH_OK );
    }

    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item = shr_sl_next( sl, NULL, 0, 0, &buffer, &size );
    for ( long i = 0; i < KEYS + KEYS / 2; i += i < KEYS ? 2 : 1 ) {

        assert( item.status == SH_OK );
        assert( item.klength == make_key( key, i ) && memcmp( item.key, key, item.klength ) == 0 );
        item = shr_sl_next( sl, item.key, item.klength, 0, &buffer, &size );
    }
    assert( item.status == SH_ERR_EMPTY );
    assert( shr_sl_count( sl ) == KEYS );

    free( buffer );
    assert( shr_sl_destroy( &sl ) == SH_OK );
}


int main( void ) {

    test_create_error_paths();
    test_create_open_close();
    test_add_get_put_remove();
    test_order();
    test_short_keys();
    test_fail_when_full();
    test_eviction( SL_EVICT_LOW );
    test_eviction( SL_EVICT_HIGH );
    test_read_only();
    test_pop_without_memory();
    alarm( 30 );                // lost keys can make a later call endless
    test_key_in_buffer();

    return 0;
}

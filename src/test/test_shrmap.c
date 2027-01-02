/*
The MIT License (MIT)

Copyright (c) 2022-2025 Bryan Karr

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
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <sys/wait.h>
#include <time.h>

#include "shared_int.h"
#include <shared_map.h>
#include <stdio.h>


static void test_create_error_paths( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;

    shm_unlink( "testmap" );
    status = shr_map_create( NULL, "testmap", 0 );
    assert( status == SH_ERR_ARG );
    assert( map == NULL );
    status = shr_map_create( &map, NULL, 0 );
    assert( status == SH_ERR_ARG );
    assert( map == NULL );
    status = shr_map_create( &map, NULL, 0 );
    assert( status == SH_ERR_ARG );
    assert( map == NULL );
    status = shr_map_create( &map, "/fake/testmap", 0 );
    assert( status == SH_ERR_PATH );
    assert( map == NULL );
    status = shr_map_create( &map, "fake/testmap", 0 );
    assert( status == SH_ERR_PATH );
    assert( map == NULL );
    int fd = shm_open( "/test",  O_RDWR | O_CREAT, FILE_MODE );
    assert( fd > 0 );
    status = shr_map_create( &map, "/test", 0 );
    assert( status == SH_ERR_EXIST );
    assert( map == NULL );
    assert( shm_unlink( "/test" ) == 0 );

}


static void test_create_map( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    shr_map_s *pmap = NULL;

    shm_unlink( "testmap" );
    status = shr_map_create( &map, "testmap", 0 );
    assert( status == SH_OK );
    assert( map != NULL );
    status = shr_map_destroy( NULL );
    assert( status == SH_ERR_ARG );
    assert( map != NULL );
    status = shr_map_destroy( &pmap );
    assert( status == SH_ERR_ARG );
    status = shr_map_destroy( &map );
    assert( status == SH_OK );
    assert( map == NULL );

}


static void test_open_close( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;

    // close error conditions
    status = shr_map_close( NULL );
    assert( status == SH_ERR_ARG );
    status = shr_map_close( &map );
    assert( status == SH_ERR_ARG );

    // open error conditions
    status = shr_map_open( NULL, "testmap" );
    assert( status == SH_ERR_ARG );
    status = shr_map_open( &map, NULL );
    assert( status == SH_ERR_ARG );
    status = shr_map_open( &map, "badmap" );
    assert( status == SH_ERR_EXIST );

    // successful open and close
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    assert( map != NULL );
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    assert( map != NULL );
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    assert( map != NULL );
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );

}


static void test_add_bucket_overflow( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    char *value = NULL;
    size_t klen = 0;
    size_t vlen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open(&map, "testmap");
    assert(status == SH_OK);
    int prev_count = shr_map_count( map );

    key = "one";
    klen = strlen(key);
    value = "test one";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "two";
    klen = strlen(key);
    value = "test two";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "three";
    klen = strlen(key);
    value = "test three";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "four";
    klen = strlen(key);
    value = "test four";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "five";
    klen = strlen(key);
    value = "test five";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "six";
    klen = strlen(key);
    value = "test six";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "seven";
    klen = strlen(key);
    value = "test seven";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "eight";
    klen = strlen(key);
    value = "test eight";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "nine";
    klen = strlen(key);
    value = "test nine";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "ten";
    klen = strlen(key);
    value = "test ten";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "eleven";
    klen = strlen(key);
    value = "test eleven";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "twelve";
    klen = strlen(key);
    value = "test twelve";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "thirteen";
    klen = strlen(key);
    value = "test thirteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "fourteen";
    klen = strlen(key);
    value = "test fourteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "fifteen";
    klen = strlen(key);
    value = "test fifteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "sixteen";
    klen = strlen(key);
    value = "test sixteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "seventeen";
    klen = strlen(key);
    value = "test seventeen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "eighteen";
    klen = strlen(key);
    value = "test eighteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "nineteen";
    klen = strlen(key);
    value = "test nineteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "twenty";
    klen = strlen(key);
    value = "test twenty";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "twenty one";
    klen = strlen(key);
    value = "test twenty one";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );

    key = "one";
    klen = strlen(key);
    value = "test one";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "two";
    klen = strlen(key);
    value = "test two";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "three";
    klen = strlen(key);
    value = "test three";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "four";
    klen = strlen(key);
    value = "test four";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "five";
    klen = strlen(key);
    value = "test five";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "six";
    klen = strlen(key);
    value = "test six";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "seven";
    klen = strlen(key);
    value = "test seven";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "eight";
    klen = strlen(key);
    value = "test eight";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "nine";
    klen = strlen(key);
    value = "test nine";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "ten";
    klen = strlen(key);
    value = "test ten";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "eleven";
    klen = strlen(key);
    value = "test eleven";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "twelve";
    klen = strlen(key);
    value = "test twelve";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "thirteen";
    klen = strlen(key);
    value = "test thirteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "fourteen";
    klen = strlen(key);
    value = "test fourteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "fifteen";
    klen = strlen(key);
    value = "test fifteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "sixteen";
    klen = strlen(key);
    value = "test sixteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "seventeen";
    klen = strlen(key);
    value = "test seventeen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "eighteen";
    klen = strlen(key);
    value = "test eighteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "nineteen";
    klen = strlen(key);
    value = "test nineteen";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "twenty";
    klen = strlen(key);
    value = "test twenty";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "twenty one";
    klen = strlen(key);
    value = "test twenty one";
    vlen = strlen(value);
    result = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );

    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_add_single_bucket( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    char *value = NULL;
    size_t klen = 0;
    size_t vlen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open(&map, "testmap");
    assert(status == SH_OK);
    int prev_count = shr_map_count( map );

    key = "one";
    klen = strlen(key);
    value = "test one";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "two";
    klen = strlen(key);
    value = "test two";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "three";
    klen = strlen(key);
    value = "test three";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "four";
    klen = strlen(key);
    value = "test four";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "five";
    klen = strlen(key);
    value = "test five";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "six";
    klen = strlen(key);
    value = "test six";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "seven";
    klen = strlen(key);
    value = "test seven";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "eight";
    klen = strlen(key);
    value = "test eight";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "nine";
    klen = strlen(key);
    value = "test nine";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "ten";
    klen = strlen(key);
    value = "test ten";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "eleven";
    klen = strlen(key);
    value = "test eleven";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "twelve";
    klen = strlen(key);
    value = "test twelve";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "thirteen";
    klen = strlen(key);
    value = "test thirteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "fourteen";
    klen = strlen(key);
    value = "test fourteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "fifteen";
    klen = strlen(key);
    value = "test fifteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "sixteen";
    klen = strlen(key);
    value = "test sixteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "seventeen";
    klen = strlen(key);
    value = "test seventeen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "eighteen";
    klen = strlen(key);
    value = "test eighteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "nineteen";
    klen = strlen(key);
    value = "test nineteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );
    key = "twenty";
    klen = strlen(key);
    value = "test twenty";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == ++prev_count );

    key = "one";
    klen = strlen(key);
    value = "test one";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "two";
    klen = strlen(key);
    value = "test two";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "three";
    klen = strlen(key);
    value = "test three";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "four";
    klen = strlen(key);
    value = "test four";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "five";
    klen = strlen(key);
    value = "test five";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "six";
    klen = strlen(key);
    value = "test six";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "seven";
    klen = strlen(key);
    value = "test seven";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "eight";
    klen = strlen(key);
    value = "test eight";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "nine";
    klen = strlen(key);
    value = "test nine";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "ten";
    klen = strlen(key);
    value = "test ten";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "eleven";
    klen = strlen(key);
    value = "test eleven";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "twelve";
    klen = strlen(key);
    value = "test twelve";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "thirteen";
    klen = strlen(key);
    value = "test thirteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "fourteen";
    klen = strlen(key);
    value = "test fourteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "fifteen";
    klen = strlen(key);
    value = "test fifteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "sixteen";
    klen = strlen(key);
    value = "test sixteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "seventeen";
    klen = strlen(key);
    value = "test seventeen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "eighteen";
    klen = strlen(key);
    value = "test eighteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "nineteen";
    klen = strlen(key);
    value = "test nineteen";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );
    key = "twenty";
    klen = strlen(key);
    value = "test twenty";
    vlen = strlen(value);
    result = shr_map_add(map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_ERR_CONFLICT);
    assert( result.token != 0 );
    assert( shr_map_count( map ) == prev_count );

    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_get_single_bucket( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );

    key = "one";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test one", result.value, result.vlength ) == 0 );
    key = "two";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test two", result.value, result.vlength ) == 0 );
    key = "three";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test three", result.value, result.vlength ) == 0 );
    key = "four";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test four", result.value, result.vlength ) == 0 );
    key = "five";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test five", result.value, result.vlength ) == 0 );
    key = "six";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test six", result.value, result.vlength ) == 0 );
    key = "seven";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test seven", result.value, result.vlength ) == 0 );
    key = "eight";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test eight", result.value, result.vlength ) == 0 );
    key = "nine";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test nine", result.value, result.vlength ) == 0 );
    key = "ten";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test ten", result.value, result.vlength ) == 0 );
    key = "eleven";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test eleven", result.value, result.vlength ) == 0 );
    key = "twelve";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test twelve", result.value, result.vlength ) == 0 );
    key = "thirteen";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test thirteen", result.value, result.vlength ) == 0 );
    key = "fourteen";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test fourteen", result.value, result.vlength ) == 0 );
    key = "fifteen";
    klen = strlen( key );
    result = shr_map_get( map, ( uint8_t * ) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != 0 );
    assert( memcmp( "test fifteen", result.value, result.vlength ) == 0 );

    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_remove_single_bucket( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    int prev_count = shr_map_count( map );

    key = "one";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test one", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "two";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test two", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "three";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * ) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test three", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "four";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test four", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "five";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test five", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "six";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test six", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "seven";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test seven", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "eight";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test eight", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "nine";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test nine", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "ten";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test ten", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "eleven";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test eleven", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "twelve";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test twelve", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "thirteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test thirteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "fourteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test fourteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "fifteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test fifteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "sixteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test sixteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "seventeen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test seventeen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "eighteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test eighteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "nineteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test nineteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "twenty";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test twenty", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_EMPTY );

    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_addv_operation( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    sm_item_s result = {0};
    sh_vec_s vector[2] = {{0}, {0}};
 
    vector[ 0 ].type = SH_ASCII_T;
    vector[ 0 ].base = "token";
    vector[ 0 ].len = 5;
    vector[ 1 ].type = SH_ASCII_T;
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    int prev_count = shr_map_count( map );

    key = "one";
    klen = strlen( key );
    result = shr_map_addv( map, ( uint8_t * ) key, klen, vector, 1, SH_TUPLE_T, &buffer, &buff_size );
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( prev_count == shr_map_count( map )  - 1 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( result.vcount == 1 );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( result.vlength == vector[ 0 ].len );
    assert( memcmp( vector[ 0 ].base, result.value, result.vlength ) == 0 );
    assert( memcmp( vector[ 0 ].base, result.vector[ 0 ].base, result.vlength ) == 0 );
    vector[ 1 ].base = "test one";
    vector[ 1 ].len = strlen( vector[ 1 ].base );
    result = shr_map_addv(map, ( uint8_t * ) key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.token != 0 );
    assert( prev_count == shr_map_count( map )  - 1 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( result.type == SH_TUPLE_T );
    assert( result.vcount == 2 );
    assert( result.vector[ 0 ].type == vector[ 0 ].type );
    assert( result.vector[ 1 ].type == vector[ 1 ].type );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( result.vector[ 1 ].len == vector[ 1 ].len );
    assert( memcmp( vector[ 0 ].base, result.vector[ 0 ].base, result.vector[ 0 ].len ) == 0 );
    assert( memcmp( vector[ 1 ].base, result.vector[ 1 ].base, result.vector[ 1 ].len ) == 0 );
    
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_get_attr_operation( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    sm_item_s result = {0};
    sh_vec_s vector[2] = {{0}, {0}};
 
    vector[ 0 ].type = SH_ASCII_T;
    vector[ 0 ].base = "token";
    vector[ 0 ].len = 5;
    vector[ 1 ].type = SH_ASCII_T;
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );

    key = "one";
    klen = strlen( key );
    result = shr_map_addv(map, (uint8_t*)key, klen, vector, 1, SH_TUPLE_T, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get_attr( map, (uint8_t*)key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.vcount == 1 );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( result.vlength == vector[ 0 ].len );
    result = shr_map_remove( map, (uint8_t*)key, klen, &buffer, &buff_size );
    vector[ 1 ].base = "test one";
    vector[ 1 ].len = strlen( vector[ 1 ].base );
    assert( result.status == SH_OK );
    result = shr_map_addv(map, (uint8_t*)key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get_attr( map, (uint8_t*)key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.type == SH_TUPLE_T );
    assert( result.vcount == 2 );
    assert( result.vector[ 0 ].type == vector[ 0 ].type );
    assert( result.vector[ 1 ].type == vector[ 1 ].type );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( result.vector[ 1 ].len == vector[ 1 ].len );
    result = shr_map_remove( map, (uint8_t*)key, klen, &buffer, &buff_size );
    
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_get_select( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    char *value = NULL;
    size_t vlen = 0;
    sm_item_s result = {0};
    sh_vec_s vector[2] = {{0}, {0}};

    vector[ 0 ].type = SH_ASCII_T;
    vector[ 0 ].base = "token";
    vector[ 0 ].len = 5;
    vector[ 1 ].type = SH_ASCII_T;

    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    key = "first value";
    klen = strlen( key );
    value = "abcdefghijklmnopqrstuvwxyz0123456789";
    vlen = strlen( value );
    result = shr_map_add( map, ( uint8_t * )key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );   
    result = shr_map_get_select( map, ( uint8_t * )key, klen, 0, 0, 36, &buffer, &buff_size );
    assert( result.status == SH_OK );   
    assert( memcmp( buffer, value, vlen ) == 0 );
    result = shr_map_get_select( map, ( uint8_t * )key, klen, 0, 26, 10, &buffer, &buff_size );
    assert( result.status == SH_OK );   
    assert( memcmp( buffer, value + 26, vlen - 26 ) == 0 );
    result = shr_map_get_select( map, ( uint8_t * )key, klen, 0, 27, 10, &buffer, &buff_size );
    assert( result.status == SH_OK );   
    assert( memcmp( buffer, value + 27, vlen - 27 ) == 0 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    
    key = "second value";
    klen = strlen( key );
    vector[ 1 ].base = "abcdefghijklmnopqrstuvwxyz0123456789";
    vector[ 1 ].len = strlen( vector[ 1 ].base );
    result = shr_map_addv(map, (uint8_t*)key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size);
    assert( result.status == SH_OK );   
    result = shr_map_get_select( map, ( uint8_t * )key, klen, 1, 0, 36, &buffer, &buff_size );
    assert( result.status == SH_OK );   
    assert( memcmp( buffer, value, vlen ) == 0 );
    result = shr_map_get_select( map, ( uint8_t * )key, klen, 1, 26, 10, &buffer, &buff_size );
    assert( result.status == SH_OK );   
    assert( memcmp( buffer, value + 26, vlen - 26 ) == 0 );
    result = shr_map_get_select( map, ( uint8_t * )key, klen, 1, 27, 10, &buffer, &buff_size );
    assert( result.status == SH_OK );   
    assert( memcmp( buffer, value + 27, vlen - 27 ) == 0 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );

    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_remove_bucket_overflow( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    int prev_count = shr_map_count( map );

    key = "one";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put one", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "two";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put two", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "three";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * ) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put three", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "four";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put four", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "five";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put five", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "six";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put six", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "seven";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put seven", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "eight";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put eight", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "nine";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put nine", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "ten";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put ten", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "eleven";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put eleven", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "twelve";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put twelve", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "thirteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put thirteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "fourteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put fourteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "fifteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put fifteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "sixteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put sixteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "seventeen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put seventeen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "eighteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put eighteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "nineteen";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put nineteen", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "twenty";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put twenty", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "twenty one";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put twenty one", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );
    key = "twenty two";
    klen = strlen( key );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map) == --prev_count );
    assert( memcmp( "test put twenty two", result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_EMPTY );

    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_put_bucket_overflow( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    char *value = NULL;
    size_t klen = 0;
    size_t vlen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open(&map, "testmap");
    assert(status == SH_OK);
    int prev_count = shr_map_count( map );
    key = "one";
    klen = strlen(key);
    value = "test one";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "two";
    klen = strlen(key);
    value = "test two";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "three";
    klen = strlen(key);
    value = "test three";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "four";
    klen = strlen(key);
    value = "test four";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "five";
    klen = strlen(key);
    value = "test five";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "six";
    klen = strlen(key);
    value = "test six";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "seven";
    klen = strlen(key);
    value = "test seven";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "eight";
    klen = strlen(key);
    value = "test eight";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "nine";
    klen = strlen(key);
    value = "test nine";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "ten";
    klen = strlen(key);
    value = "test ten";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "eleven";
    klen = strlen(key);
    value = "test eleven";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twelve";
    klen = strlen(key);
    value = "test twelve";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "thirteen";
    klen = strlen(key);
    value = "test thirteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "fourteen";
    klen = strlen(key);
    value = "test fourteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "fifteen";
    klen = strlen(key);
    value = "test fifteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "sixteen";
    klen = strlen(key);
    value = "test sixteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "seventeen";
    klen = strlen( key );
    value = "test seventeen";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "eighteen";
    klen = strlen(key);
    value = "test eighteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "nineteen";
    klen = strlen(key);
    value = "test nineteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twenty";
    klen = strlen(key);
    value = "test twenty";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twenty one";
    klen = strlen( key );
    value = "test twenty one";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twenty two";
    klen = strlen( key );
    value = "test twenty two";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.value == NULL );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) - 1);


    prev_count = shr_map_count( map );
    key = "one";
    klen = strlen( key );
    value = "test put one";
    vlen = strlen( value );
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert( result.status == SH_OK );
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    assert( prev_count == shr_map_count( map ) );
    key = "two";
    klen = strlen(key);
    value = "test put two";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "three";
    klen = strlen(key);
    value = "test put three";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "four";
    klen = strlen(key);
    value = "test put four";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "five";
    klen = strlen(key);
    value = "test put five";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "six";
    klen = strlen(key);
    value = "test put six";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "seven";
    klen = strlen(key);
    value = "test put seven";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "eight";
    klen = strlen(key);
    value = "test put eight";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "nine";
    klen = strlen(key);
    value = "test put nine";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "ten";
    klen = strlen(key);
    value = "test put ten";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "eleven";
    klen = strlen(key);
    value = "test put eleven";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twelve";
    klen = strlen(key);
    value = "test put twelve";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "thirteen";
    klen = strlen(key);
    value = "test put thirteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "fourteen";
    klen = strlen(key);
    value = "test put fourteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "fifteen";
    klen = strlen(key);
    value = "test put fifteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "sixteen";
    klen = strlen(key);
    value = "test put sixteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "seventeen";
    klen = strlen(key);
    value = "test put seventeen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "eighteen";
    klen = strlen(key);
    value = "test put eighteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "nineteen";
    klen = strlen(key);
    value = "test put nineteen";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twenty";
    klen = strlen(key);
    value = "test put twenty";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twenty one";
    klen = strlen(key);
    value = "test put twenty one";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );
    key = "twenty two";
    klen = strlen(key);
    value = "test put twenty two";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( result.value != NULL );
    assert( memcmp( value, result.value, vlen ) != 0 );
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count == shr_map_count( map ) );

    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_putv_operation( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    sm_item_s result = {0};
    sh_vec_s vector[2] = {{0}, {0}};
 
    vector[ 0 ].type = SH_ASCII_T;
    vector[ 0 ].base = "putv token";
    vector[ 0 ].len = 5;
    vector[ 1 ].type = SH_ASCII_T;
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    int prev_count = shr_map_count( map );

    key = "one putv";
    klen = strlen( key );
    result = shr_map_putv(map, ( uint8_t * )key, klen, vector, 1, SH_TUPLE_T, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( prev_count == shr_map_count( map )  - 1 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( result.vcount == 1 );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( result.vlength == vector[ 0 ].len );
    assert( memcmp( vector[ 0 ].base, result.value, result.vlength ) == 0 );
    assert( memcmp( vector[ 0 ].base, result.vector[ 0 ].base, result.vlength ) == 0 );
    vector[ 1 ].base = "test putv one";
    vector[ 1 ].len = strlen( vector[ 1 ].base );
    result = shr_map_putv(map, ( uint8_t * ) key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( prev_count == shr_map_count( map )  - 1 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( result.type == SH_TUPLE_T );
    assert( result.vcount == 2 );
    assert( result.vector[ 0 ].type == vector[ 0 ].type );
    assert( result.vector[ 1 ].type == vector[ 1 ].type );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( result.vector[ 1 ].len == vector[ 1 ].len );
    assert( memcmp( vector[ 0 ].base, result.vector[ 0 ].base, result.vector[ 0 ].len ) == 0 );
    assert( memcmp( vector[ 1 ].base, result.vector[ 1 ].base, result.vector[ 1 ].len ) == 0 );
    
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_is_valid(void)
{
    sh_status_e status;
    shr_map_s *map = NULL;
    shm_unlink("testmap");
    assert(!shr_map_is_valid(NULL));
    assert(!shr_map_is_valid(""));
    assert(!shr_map_is_valid("testmap"));
    int fd = shm_open("testmap", O_RDWR | O_CREAT | O_EXCL, FILE_MODE);
    assert(fd > 0);
    int rc = ftruncate(fd, PAGE_SIZE >> 1);
    assert(rc == 0);
    assert(!shr_map_is_valid("testmap"));
    rc = ftruncate(fd, PAGE_SIZE);
    assert(rc == 0);
    assert(!shr_map_is_valid("testmap"));
    shm_unlink("testmap");
    status = shr_map_create(&map, "testmap", 0);
    assert(status == SH_OK);
    assert(shr_map_is_valid("testmap"));
    status = shr_map_destroy(&map);
    assert(status == SH_OK);
}


static void test_update_operation( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    char *value = NULL;
    size_t vlen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    int prev_count = shr_map_count( map );

    key = "one update";
    klen = strlen( key );
    value = "test one";
    vlen = strlen( value );

    result = shr_map_add(map, ( uint8_t * ) key, klen, value, vlen, &buffer, &buff_size);
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map )  - 1 );
    value = "test one update";
    vlen = strlen( value );
    result = shr_map_update( map, ( uint8_t * ) key, klen, value, vlen, &buffer, &buff_size, 0 );
    assert( result.status == SH_ERR_ARG );
    result = shr_map_update( map, ( uint8_t * ) key, klen, value, vlen, &buffer, &buff_size, result.token + 1 );
    assert( result.status == SH_ERR_CONFLICT );
    result = shr_map_update( map, ( uint8_t * ) key, klen, value, vlen, &buffer, &buff_size, result.token );
    assert( result.status == SH_OK );
    assert( result.vlength == strlen( "test one") );
    assert( memcmp( "test one", result.value, result.vlength ) == 0 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( result.vlength == vlen );
    assert( memcmp( value, result.value, result.vlength ) == 0 );
    
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_updatev_operation( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    sm_item_s result = {0};
    sh_vec_s vector[2] = {{0}, {0}};
 
    vector[ 0 ].type = SH_ASCII_T;
    vector[ 0 ].base = "token";
    vector[ 0 ].len = 5;
    vector[ 1 ].type = SH_ASCII_T;
    vector[ 1 ].base = "test one";
    vector[ 1 ].len = strlen( vector[ 1 ].base );
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    int prev_count = shr_map_count( map );

    key = "one updatev";
    klen = strlen( key );

    result = shr_map_addv(map, ( uint8_t * ) key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size);
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map )  - 1 );
    vector[ 1 ].base = "test one update";
    vector[ 1 ].len = strlen( vector[ 1 ].base );
    result = shr_map_updatev( map, ( uint8_t * ) key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size, 0 );
    assert( result.status == SH_ERR_ARG );
    result = shr_map_updatev( map, ( uint8_t * ) key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size, result.token - 1 );
    assert( result.status == SH_ERR_CONFLICT );
    result = shr_map_updatev( map, ( uint8_t * ) key, klen, vector, 2, SH_TUPLE_T, &buffer, &buff_size, result.token );
    assert( result.status == SH_OK );
    assert( result.vcount == 2 );
    assert( result.vector[ 0 ].type == vector[ 0 ].type );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( memcmp( vector[ 0 ].base, result.vector[ 0 ].base, result.vector[ 0 ].len ) == 0 );
    assert( result.vector[ 1 ].type == vector[ 1 ].type );
    assert( result.vector[ 1 ].len == strlen("test one") );
    assert( memcmp( "test one", result.vector[ 1 ].base, result.vector[ 1 ].len ) == 0 );
    result = shr_map_remove( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( result.type == SH_TUPLE_T );
    assert( result.vcount == 2 );
    assert( result.vector[ 0 ].type == vector[ 0 ].type );
    assert( result.vector[ 1 ].type == vector[ 1 ].type );
    assert( result.vector[ 0 ].len == vector[ 0 ].len );
    assert( result.vector[ 1 ].len == vector[ 1 ].len );
    assert( memcmp( vector[ 0 ].base, result.vector[ 0 ].base, result.vector[ 0 ].len ) == 0 );
    assert( memcmp( vector[ 1 ].base, result.vector[ 1 ].base, result.vector[ 1 ].len ) == 0 );
    
    status = shr_map_close( &map );
    assert( status == SH_OK );
    assert( map == NULL );
    free( buffer );
}


static void test_delete_operation( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    size_t klen = 0;
    char *value = NULL;
    size_t vlen = 0;
    long token = 0;
    sm_item_s result = {0};
 
    status = shr_map_open( &map, "testmap" );
    assert( status == SH_OK );
    int prev_count = shr_map_count( map );

    key = "one delete";
    klen = strlen( key );
    value = "test one";
    vlen = strlen( value );

    result = shr_map_add( map, ( uint8_t * ) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    token = result.token;
    assert( prev_count == shr_map_count( map ) - 1 );
    result = shr_map_delete( map, ( uint8_t * ) key, klen, &buffer, &buff_size, 0 );
    assert( result.status == SH_ERR_ARG );
    assert( prev_count == shr_map_count( map ) - 1 );
    result = shr_map_delete( map, ( uint8_t * ) key, klen, &buffer, &buff_size, token );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( memcmp( value, result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_EMPTY );

    key = "two delete";
    klen = strlen( key );
    value = "test two";
    vlen = strlen( value );

    result = shr_map_add( map, ( uint8_t * ) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    token = result.token;
    assert( prev_count == shr_map_count( map ) - 1 );
    value = "test two update";
    vlen = strlen( value );
    result = shr_map_update( map, ( uint8_t * ) key, klen, value, vlen, &buffer, &buff_size, result.token );
    assert( result.status == SH_OK );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.token != token );
    token = result.token;
    result = shr_map_delete( map, ( uint8_t * ) key, klen, &buffer, &buff_size, token );
    assert( result.status == SH_OK );
    assert( prev_count == shr_map_count( map ) );
    assert( memcmp( value, result.value, result.vlength ) == 0 );
    result = shr_map_get( map, ( uint8_t * )key, klen, &buffer, &buff_size );
    assert( result.status == SH_ERR_EMPTY );
    free( buffer );
    status = shr_map_close( &map );
    assert( status == SH_OK );
}


static void test_put_bucket_eviction( void ) {

    sh_status_e status;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char *key = NULL;
    char *value = NULL;
    size_t klen = 0;
    size_t vlen = 0;
    sm_item_s result = {0};
 
    status = shr_map_open(&map, "testmap");
    assert(status == SH_OK);
    int prev_count = shr_map_count( map );
    key = "one";
    klen = strlen(key);
    value = "test one 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 1 == shr_map_count( map ) );
    key = "two";
    klen = strlen(key);
    value = "test two 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 2 == shr_map_count( map ) );
    key = "three";
    klen = strlen(key);
    value = "test three 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 3 == shr_map_count( map ) );
    key = "four";
    klen = strlen(key);
    value = "test four 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 4 == shr_map_count( map ) );
    key = "five";
    klen = strlen(key);
    value = "test five 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 5 == shr_map_count( map ) );
    key = "six";
    klen = strlen(key);
    value = "test six 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 6 == shr_map_count( map ) );
    key = "seven";
    klen = strlen(key);
    value = "test seven 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 7 == shr_map_count( map ) );
    key = "eight";
    klen = strlen(key);
    value = "test eight 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 8 == shr_map_count( map ) );
    key = "nine";
    klen = strlen(key);
    value = "test nine 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 9 == shr_map_count( map ) );
    key = "ten";
    klen = strlen(key);
    value = "test ten 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 10 == shr_map_count( map ) );
    key = "eleven";
    klen = strlen(key);
    value = "test eleven 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 11 == shr_map_count( map ) );
    key = "twelve";
    klen = strlen(key);
    value = "test twelve 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 12 == shr_map_count( map ) );
    key = "thirteen";
    klen = strlen(key);
    value = "test thirteen 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 13 == shr_map_count( map ) );
    key = "fourteen";
    klen = strlen(key);
    value = "test fourteen 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 14 == shr_map_count( map ) );
    key = "fifteen";
    klen = strlen(key);
    value = "test fifteen 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 15 == shr_map_count( map ) );
    key = "sixteen";
    klen = strlen(key);
    value = "test sixteen 1234567890123456789012345678901234567890";
    vlen = strlen(value);
    result = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    result = shr_map_get( map, (uint8_t*)key, klen, &buffer, &buff_size);
    assert(result.status == SH_OK);
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 16  == shr_map_count( map ) );
    key = "seventeen";
    klen = strlen( key );
    value = "test seventeen 1234567890123456789012345678901234567890";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.value == NULL );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 17 == shr_map_count( map ) );
    key = "eighteen";
    klen = strlen( key );
    value = "test eighteen 1234567890123456789012345678901234567890";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.value == NULL );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 18 == shr_map_count( map ) );
    key = "nineteen";
    klen = strlen( key );
    value = "test nineteen 1234567890123456789012345678901234567890";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.value == NULL );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 19 == shr_map_count( map ) );
    key = "twenty";
    klen = strlen( key );
    value = "test twenty 1234567890123456789012345678901234567890";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.value == NULL );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 20 == shr_map_count( map ) );
    key = "twenty one";
    klen = strlen( key );
    value = "test twenty one 1234567890123456789012345678901234567890";
    vlen = strlen( value );
    result = shr_map_put( map, (uint8_t*) key, klen, value, vlen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( result.value == NULL );
    result = shr_map_get( map, (uint8_t*) key, klen, &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( memcmp( value, result.value, vlen ) == 0 );
    assert( prev_count + 20 == shr_map_count( map ) );
    free( buffer );
    status = shr_map_close( &map );
    assert( status == SH_OK );
}


static void test_fail_when_full( void ) {

    shr_map_s *map = NULL;
    shr_map_s *other = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char key[ 32 ];
    char value[ 64 ];
    sm_item_s result = {0};

    assert( shr_map_create_mode( &map, "testfail", 4096, 7 ) == SH_ERR_ARG );
    assert( shr_map_create_mode( &map, "testfail", 4096, SM_FAIL_WHEN_FULL ) == SH_OK );
    assert( shr_map_when_full( map ) == SM_FAIL_WHEN_FULL );

    // the mode is kept in the map, so every handle sees it
    assert( shr_map_open( &other, "testfail" ) == SH_OK );
    assert( shr_map_when_full( other ) == SM_FAIL_WHEN_FULL );
    assert( shr_map_close( &other ) == SH_OK );

    // fill until the limit refuses a put
    int n = 0;
    for ( ; n < 1000; n++ ) {

        snprintf( key, sizeof(key), "key %d", n );
        snprintf( value, sizeof(value), "value %d 1234567890123456789012345678901234567890", n );
        result = shr_map_put( map, (uint8_t*) key, strlen( key ), value, strlen( value ),
                              &buffer, &buff_size );
        if ( result.status != SH_OK ) {

            break;
        }
    }

    assert( result.status == SH_ERR_NOMEM );
    assert( n >= 20 );
    assert( shr_map_count( map ) == n );

    // nothing was evicted, and the refused key is absent
    for ( int i = 0; i < n; i++ ) {

        snprintf( key, sizeof(key), "key %d", i );
        snprintf( value, sizeof(value), "value %d 1234567890123456789012345678901234567890", i );
        result = shr_map_get( map, (uint8_t*) key, strlen( key ), &buffer, &buff_size );
        assert( result.status == SH_OK );
        assert( result.vlength == strlen( value ) );
        assert( memcmp( value, result.value, result.vlength ) == 0 );
    }

    snprintf( key, sizeof(key), "key %d", n );
    result = shr_map_get( map, (uint8_t*) key, strlen( key ), &buffer, &buff_size );
    assert( result.status == SH_ERR_NO_MATCH );

    // a remove makes room for a pair of the same size in the same bucket
    snprintf( key, sizeof(key), "key %d", 0 );
    snprintf( value, sizeof(value), "value %d 1234567890123456789012345678901234567890", 0 );
    result = shr_map_remove( map, (uint8_t*) key, strlen( key ), &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map ) == n - 1 );
    result = shr_map_add( map, (uint8_t*) key, strlen( key ), value, strlen( value ),
                          &buffer, &buff_size );
    assert( result.status == SH_OK );
    assert( shr_map_count( map ) == n );

    // the default mode evicts
    assert( shr_map_destroy( &map ) == SH_OK );
    assert( shr_map_create( &map, "testfail", 4096 ) == SH_OK );
    assert( shr_map_when_full( map ) == SM_EVICT_WHEN_FULL );
    assert( shr_map_destroy( &map ) == SH_OK );
    free( buffer );
}


// scans the whole map from a fresh cursor; marks seen[i] for key "scan-<i>"
static long scan_all( shr_map_s *map, uint8_t *prefix, size_t plen, long after,
                      int flags, int *seen, int n, long *max_token ) {

    uint64_t cursor = 0;
    void *buffer = NULL;
    size_t buff_size = 0;
    long returned = 0;

    while ( true ) {

        sm_item_s item = shr_map_scan( map, &cursor, prefix, plen, after, flags,
                                       &buffer, &buff_size );
        if ( item.status == SH_ERR_EMPTY ) {

            assert( cursor == 0 );
            break;
        }

        assert( item.status == SH_OK );
        assert( item.key != NULL && item.klength > 5 );
        assert( memcmp( item.key, "scan-", 5 ) == 0 );
        char kbuf[ 32 ] = {0};
        memcpy( kbuf, item.key, item.klength );
        int k = atoi( kbuf + 5 );
        assert( k >= 0 && k < n );
        seen[ k ]++;
        returned++;
        assert( item.token > after );
        if ( max_token != NULL && item.token > *max_token ) {

            *max_token = item.token;
        }

        char vbuf[ 64 ];
        snprintf( vbuf, sizeof(vbuf), "value of scan-%d", k );
        assert( item.vlength >= strlen( vbuf ) );
        if ( flags & SM_SCAN_KEYS_ONLY ) {

            assert( item.value == NULL );

        } else {

            assert( memcmp( item.value, vbuf, strlen( vbuf ) ) == 0 );
            assert( item.vcount == 1 && item.vector[ 0 ].base == item.value );
        }
    }

    free( buffer );
    return returned;
}


static void put_scan_key( shr_map_s *map, int k, char *suffix ) {

    char key[ 32 ];
    char value[ 64 ];
    void *buffer = NULL;
    size_t buff_size = 0;

    snprintf( key, sizeof(key), "scan-%d", k );
    snprintf( value, sizeof(value), "value of scan-%d%s", k, suffix );
    sm_item_s item = shr_map_put( map, (uint8_t*) key, strlen( key ), value, strlen( value ),
                                  &buffer, &buff_size );
    assert( item.status == SH_OK );
    free( buffer );
}


static void test_scan( void ) {

    enum { N = 500, MORE = 400 };
    static int seen[ N + MORE ];
    shr_map_s *map = NULL;
    uint64_t cursor = 0;
    void *buffer = NULL;
    size_t buff_size = 0;

    assert( shr_map_create( &map, "testscan", 0 ) == SH_OK );

    // arguments, and an empty map
    assert( shr_map_scan( NULL, &cursor, NULL, 0, 0, 0, &buffer, &buff_size ).status == SH_ERR_ARG );
    assert( shr_map_scan( map, NULL, NULL, 0, 0, 0, &buffer, &buff_size ).status == SH_ERR_ARG );
    assert( shr_map_scan( map, &cursor, NULL, 3, 0, 0, &buffer, &buff_size ).status == SH_ERR_ARG );
    assert( shr_map_scan( map, &cursor, NULL, 0, 0, 2, &buffer, &buff_size ).status == SH_ERR_ARG );
    cursor = 21;
    assert( shr_map_scan( map, &cursor, NULL, 0, 0, 0, &buffer, &buff_size ).status == SH_ERR_ARG );
    cursor = 0;
    assert( shr_map_scan( map, &cursor, NULL, 0, 0, 0, &buffer, &buff_size ).status == SH_ERR_EMPTY );
    assert( cursor == 0 );

    // enough keys that the index grows several times
    for ( int k = 0; k < N; k++ ) {

        put_scan_key( map, k, "" );
    }

    // every key once: nothing changes during the scan
    memset( seen, 0, sizeof(seen) );
    long max_token = 0;
    assert( scan_all( map, NULL, 0, 0, 0, seen, N, &max_token ) == N );
    for ( int k = 0; k < N; k++ ) {

        assert( seen[ k ] == 1 );
    }

    // keys only
    memset( seen, 0, sizeof(seen) );
    assert( scan_all( map, NULL, 0, 0, SM_SCAN_KEYS_ONLY, seen, N, NULL ) == N );

    // prefix: scan-1, scan-1x, scan-1xx
    memset( seen, 0, sizeof(seen) );
    long want = 0;
    for ( int k = 0; k < N; k++ ) {

        char key[ 32 ];
        snprintf( key, sizeof(key), "scan-%d", k );
        want += ( strncmp( key, "scan-1", 6 ) == 0 );
    }
    assert( scan_all( map, (uint8_t*) "scan-1", 6, 0, 0, seen, N, NULL ) == want );
    assert( scan_all( map, (uint8_t*) "nothing", 7, 0, 0, seen, N, NULL ) == 0 );
    assert( scan_all( map, (uint8_t*) "scan-123", 8, 0, 0, seen, N, NULL ) == 1 );

    // after a token: only what was written since
    put_scan_key( map, 7, " again" );
    put_scan_key( map, 77, " again" );
    memset( seen, 0, sizeof(seen) );
    assert( scan_all( map, NULL, 0, max_token, SM_SCAN_KEYS_ONLY, seen, N, NULL ) == 2 );
    assert( seen[ 7 ] == 1 && seen[ 77 ] == 1 );

    // the index grows between calls: every key present throughout is found
    memset( seen, 0, sizeof(seen) );
    cursor = 0;
    int added = 0;
    while ( true ) {

        sm_item_s item = shr_map_scan( map, &cursor, NULL, 0, 0, SM_SCAN_KEYS_ONLY,
                                       &buffer, &buff_size );
        if ( item.status == SH_ERR_EMPTY ) {

            break;
        }

        assert( item.status == SH_OK );
        char kbuf[ 32 ] = {0};
        memcpy( kbuf, item.key, item.klength );
        seen[ atoi( kbuf + 5 ) ]++;
        for ( int j = 0; j < 4 && added < MORE; j++, added++ ) {

            put_scan_key( map, N + added, "" );
        }
    }

    assert( added == MORE );
    for ( int k = 0; k < N; k++ ) {

        assert( seen[ k ] >= 1 );
    }

    free( buffer );
    assert( shr_map_destroy( &map ) == SH_OK );
}


static void put_key( shr_map_s *map, char *key, char *value ) {

    void *buffer = NULL;
    size_t buff_size = 0;
    sm_item_s item = shr_map_put( map, (uint8_t*) key, strlen( key ), value, strlen( value ),
                                  &buffer, &buff_size );
    assert( item.status == SH_OK );
    free( buffer );
}


static double elapsed( struct timespec *since ) {

    struct timespec now;
    clock_gettime( CLOCK_MONOTONIC, &now );
    return ( now.tv_sec - since->tv_sec ) + ( now.tv_nsec - since->tv_nsec ) / 1e9;
}


static void test_notify( void ) {

    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    struct timespec short_wait = { .tv_sec = 0, .tv_nsec = 50000000 };
    struct timespec start;

    assert( shr_map_create( &map, "testnotify", 0 ) == SH_OK );
    assert( shr_map_changes( NULL ) == -1 );
    assert( shr_map_wait( NULL, 0, NULL ) == SH_ERR_ARG );
    struct timespec bad = { .tv_sec = 0, .tv_nsec = 1000000000L };
    assert( shr_map_wait( map, 0, &bad ) == SH_ERR_ARG );

    // every change counts once, reads do not
    long c0 = shr_map_changes( map );
    put_key( map, "one", "1" );
    assert( shr_map_changes( map ) == c0 + 1 );
    put_key( map, "one", "uno" );                // replace
    assert( shr_map_changes( map ) == c0 + 2 );
    assert( shr_map_get( map, (uint8_t*) "one", 3, &buffer, &buff_size ).status == SH_OK );
    assert( shr_map_changes( map ) == c0 + 2 );
    assert( shr_map_remove( map, (uint8_t*) "one", 3, &buffer, &buff_size ).status == SH_OK );
    assert( shr_map_changes( map ) == c0 + 3 );
    assert( shr_map_remove( map, (uint8_t*) "one", 3, &buffer, &buff_size ).status != SH_OK );
    assert( shr_map_changes( map ) == c0 + 3 );
    assert( shr_map_wake( map ) == SH_OK );
    assert( shr_map_changes( map ) == c0 + 4 );

    // a count already passed returns at once; an unchanged one times out
    assert( shr_map_wait( map, c0, NULL ) == SH_OK );
    clock_gettime( CLOCK_MONOTONIC, &start );
    assert( shr_map_wait( map, shr_map_changes( map ), &short_wait ) == SH_ERR_EMPTY );
    assert( elapsed( &start ) >= 0.045 );

    // a change in another process wakes a waiter here
    long seen = shr_map_changes( map );
    pid_t child = fork();
    assert( child >= 0 );
    if ( child == 0 ) {

        shr_map_s *other = NULL;
        usleep( 100000 );
        if ( shr_map_open( &other, "testnotify" ) != SH_OK ) {

            _exit( 1 );
        }
        put_key( other, "two", "2" );
        shr_map_close( &other );
        _exit( 0 );
    }

    struct timespec long_wait = { .tv_sec = 5, .tv_nsec = 0 };
    clock_gettime( CLOCK_MONOTONIC, &start );
    assert( shr_map_wait( map, seen, &long_wait ) == SH_OK );
    assert( elapsed( &start ) < 4.0 );
    int wstatus = 0;
    assert( waitpid( child, &wstatus, 0 ) == child && WIFEXITED( wstatus ) &&
            WEXITSTATUS( wstatus ) == 0 );
    assert( shr_map_changes( map ) == seen + 1 );

    // shr_map_wake from another process ends a wait without limit
    seen = shr_map_changes( map );
    child = fork();
    assert( child >= 0 );
    if ( child == 0 ) {

        shr_map_s *other = NULL;
        usleep( 100000 );
        if ( shr_map_open( &other, "testnotify" ) != SH_OK ) {

            _exit( 1 );
        }
        shr_map_wake( other );
        shr_map_close( &other );
        _exit( 0 );
    }

    assert( shr_map_wait( map, seen, NULL ) == SH_OK );
    assert( waitpid( child, &wstatus, 0 ) == child && WEXITSTATUS( wstatus ) == 0 );

    // the feed: a call that ends alone raises the mark past every token
    // drawn, so a scan after it returns only later writes
    long mark = shr_map_mark( map );
    sm_item_s item = shr_map_get( map, (uint8_t*) "two", 3, &buffer, &buff_size );
    assert( item.status == SH_OK );
    assert( mark >= item.token );
    put_key( map, "three", "3" );
    put_key( map, "two", "deux" );
    uint64_t cursor = 0;
    int found = 0;
    while ( true ) {

        item = shr_map_scan( map, &cursor, NULL, 0, mark, SM_SCAN_KEYS_ONLY, &buffer, &buff_size );
        if ( item.status != SH_OK ) {

            break;
        }
        assert( item.token > mark );
        found++;
    }
    assert( item.status == SH_ERR_EMPTY );
    assert( found == 2 );

    free( buffer );
    assert( shr_map_destroy( &map ) == SH_OK );
}


/*
    a slot that is emptied keeps the token of the entry it had, so that a thread
    that is late in moving entries to a larger index does not take it for one
    that was never used (R5e in shared_map.c); and it is used again
*/
static void test_emptied_slots( void ) {

    enum { DESC_SEG = 5, ENTRIES = 4, LAST = 20 };
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    char key[ 16 ];

    shm_unlink( "testslots" );
    assert( shr_map_create( &map, "testslots", 0 ) == SH_OK );
    long *array = ( (shr_base_s*) map )->current->array;
    long index = array[ BASE ];
    long bucket = array[ index + DESC_SEG ];

    // many more than there are slots, one or a few at a time
    for ( int i = 0; i < 1000; i++ ) {

        int n = 1 + i % 5;
        for ( int j = 0; j < n; j++ ) {

            sprintf( key, "%d-%d", i, j );
            assert( shr_map_add( map, (uint8_t*) key, strlen( key ), "value", 5,
                                 &buffer, &buff_size ).status == SH_OK );
        }
        for ( int j = 0; j < n; j++ ) {

            sprintf( key, "%d-%d", i, j );
            assert( shr_map_remove( map, (uint8_t*) key, strlen( key ),
                                    &buffer, &buff_size ).status == SH_OK );
        }
    }
    array = ( (shr_base_s*) map )->current->array;
    assert( array[ BASE ] == index );       // no larger index was needed

    int used = 0;
    for ( int i = 0; i < LAST; i++ ) {

        long *entry = &array[ bucket + ENTRIES + 2 * i ];
        assert( entry[ 0 ] == 0 );
        used += entry[ 1 ] != 0;
    }
    assert( used == 5 );

    free( buffer );
    assert( shr_map_destroy( &map ) == SH_OK );
}


/*
    a handle that has mapped less of the map than there is adds to one that is
    full: the pair that it evicts from a full bucket can lie beyond what it has
    mapped, and must be mapped before it is freed
*/
static void test_evict_unmapped( void ) {

    enum { ROUNDS = 40, FIRST = 1800, LAST = 40000, FEW = 600 };
    char value[ 56 ];
    memset( value, 1, sizeof(value) );
    void *buffer = NULL;
    size_t buff_size = 0;
    int behind = 0;

    // each map has another hash seed
    for ( int i = 0; i < ROUNDS; i++ ) {

        shr_map_s *map = NULL;
        shr_map_s *late = NULL;
        shm_unlink( "testlate" );
        assert( shr_map_create( &map, "testlate", 786432 ) == SH_OK );

        long key = 1;
        for ( ; key < FIRST; key++ ) {

            assert( shr_map_add( map, (uint8_t*) &key, sizeof(key), value, sizeof(value),
                                 &buffer, &buff_size ).status == SH_OK );
        }

        // small blocks, so that this handle later needs no new memory, which
        // it would have to map
        assert( shr_map_open( &late, "testlate" ) == SH_OK );
        for ( long k = -FEW; k < 0; k++ ) {

            assert( shr_map_add( late, (uint8_t*) &k, sizeof(k), value, sizeof(long),
                                 &buffer, &buff_size ).status == SH_OK );
        }
        for ( long k = -FEW; k < 0; k++ ) {

            ( void ) shr_map_remove( late, (uint8_t*) &k, sizeof(k), &buffer, &buff_size );
        }

        for ( ; key < LAST; key++ ) {

            assert( shr_map_add( map, (uint8_t*) &key, sizeof(key), value, sizeof(value),
                                 &buffer, &buff_size ).status == SH_OK );
        }

        long *array = ( (shr_base_s*) map )->current->array;
        behind += ( (shr_base_s*) late )->current->slots < array[ DATA_ALLOC ];
        for ( long k = -FEW; k < 0; k++ ) {

            assert( shr_map_add( late, (uint8_t*) &k, sizeof(k), value, sizeof(long),
                                 &buffer, &buff_size ).status == SH_OK );
        }

        // and the map still works
        for ( ; key < LAST + 5000; key++ ) {

            assert( shr_map_add( map, (uint8_t*) &key, sizeof(key), value, sizeof(value),
                                 &buffer, &buff_size ).status == SH_OK );
            sm_item_s item = shr_map_get( late, (uint8_t*) &key, sizeof(key), &buffer, &buff_size );
            assert( item.status == SH_OK );
            assert( item.vlength == sizeof(value) );
            assert( memcmp( item.value, value, sizeof(value) ) == 0 );
        }

        assert( shr_map_close( &late ) == SH_OK );
        assert( shr_map_destroy( &map ) == SH_OK );
    }

    assert( behind > 0 );
    free( buffer );
}


/*
    a process killed after it published an entry and before it raised COUNT
    leaves the key in a map whose count is 0
*/
static void test_count_too_low( void ) {

    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t buff_size = 0;
    uint8_t *key = (uint8_t*) "key";
    uint8_t *other = (uint8_t*) "other";
    uint64_t cursor = 0;

    shm_unlink( "testcount" );
    assert( shr_map_create( &map, "testcount", 0 ) == SH_OK );
    long token = shr_map_add( map, key, 3, "value", 5, &buffer, &buff_size ).token;
    long *count = &( (shr_base_s*) map )->current->array[ COUNT ];
    *count = 0;

    assert( shr_map_get( map, key, 3, &buffer, &buff_size ).status == SH_OK );
    assert( shr_map_get_attr( map, key, 3, &buffer, &buff_size ).status == SH_OK );
    assert( shr_map_get_select( map, key, 3, 0, 0, 5, &buffer, &buff_size ).status == SH_OK );
    assert( shr_map_scan( map, &cursor, NULL, 0, 0, 0, &buffer, &buff_size ).status == SH_OK );
    assert( shr_map_scan( map, &cursor, NULL, 0, 0, 0, &buffer, &buff_size ).status == SH_ERR_EMPTY );
    assert( cursor == 0 );
    assert( shr_map_get( map, other, 5, &buffer, &buff_size ).status == SH_ERR_EMPTY );
    assert( shr_map_delete( map, key, 3, &buffer, &buff_size, token ).status == SH_OK );

    assert( shr_map_add( map, key, 3, "value", 5, &buffer, &buff_size ).status == SH_OK );
    *count = 0;
    assert( shr_map_remove( map, key, 3, &buffer, &buff_size ).status == SH_OK );
    *count = 0;
    assert( shr_map_get( map, key, 3, &buffer, &buff_size ).status == SH_ERR_EMPTY );

    free( buffer );
    assert( shr_map_destroy( &map ) == SH_OK );
}


static void test_read_only( void ) {

    shr_map_s *map = NULL;
    shr_map_s *ro = NULL;
    void *buffer = NULL;
    size_t size = 0;
    sm_item_s item;
    uint8_t key[] = "key";
    char value[] = "value";
    sh_vec_s vec[ 1 ] = { { .type = SH_ASCII_T, .len = 5, .base = value } };

    shm_unlink( "testmap" );
    assert( shr_map_create( &map, "testmap", 0 ) == SH_OK );
    assert( !shr_map_is_read_only( map ) );
    assert( !shr_map_is_read_only( NULL ) );
    item = shr_map_add( map, key, 3, value, 5, &buffer, &size );
    assert( item.status == SH_OK );
    long token = item.token;

    assert( shr_map_open_mode( NULL, "testmap", SM_READ_ONLY ) == SH_ERR_ARG );
    assert( shr_map_open_mode( &ro, NULL, SM_READ_ONLY ) == SH_ERR_ARG );
    assert( shr_map_open_mode( &ro, "testmap", (sm_open_e) 5 ) == SH_ERR_ARG );
    assert( shr_map_open_mode( &ro, "nomap", SM_READ_ONLY ) == SH_ERR_EXIST );
    assert( shr_map_open_mode( &ro, "testmap", SM_READ_ONLY ) == SH_OK );
    assert( shr_map_is_read_only( ro ) );

    // every call that changes the map is refused
    assert( shr_map_add( ro, (uint8_t*) "new", 3, value, 5, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_map_addv( ro, (uint8_t*) "new", 3, vec, 1, SH_TUPLE_T, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_map_put( ro, key, 3, value, 5, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_map_putv( ro, key, 3, vec, 1, SH_TUPLE_T, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_map_update( ro, key, 3, value, 5, &buffer, &size, token ).status == SH_ERR_ACCESS );
    assert( shr_map_updatev( ro, key, 3, vec, 1, SH_TUPLE_T, &buffer, &size, token ).status == SH_ERR_ACCESS );
    assert( shr_map_remove( ro, key, 3, &buffer, &size ).status == SH_ERR_ACCESS );
    assert( shr_map_delete( ro, key, 3, &buffer, &size, token ).status == SH_ERR_ACCESS );
    assert( shr_map_destroy( &ro ) == SH_ERR_ACCESS );
    assert( ro != NULL );
    assert( shr_map_count( ro ) == 1 );

    // and every read works
    item = shr_map_get( ro, key, 3, &buffer, &size );
    assert( item.status == SH_OK && item.vlength == 5 && memcmp( item.value, value, 5 ) == 0 );
    assert( item.token == token );
    assert( shr_map_get_attr( ro, key, 3, &buffer, &size ).status == SH_OK );
    assert( shr_map_get_select( ro, key, 3, 0, 1, 3, &buffer, &size ).status == SH_OK );
    uint64_t cursor = 0;
    item = shr_map_scan( ro, &cursor, NULL, 0, 0, 0, &buffer, &size );
    assert( item.status == SH_OK && item.klength == 3 );
    long seen = shr_map_changes( ro );
    assert( seen >= 0 && shr_map_mark( ro ) >= 0 );

    // it sees what a writable handle does, and can wake its own waiters
    assert( shr_map_put( map, key, 3, "other", 5, &buffer, &size ).status == SH_OK );
    assert( shr_map_changes( ro ) != seen );
    item = shr_map_get( ro, key, 3, &buffer, &size );
    assert( item.status == SH_OK && memcmp( item.value, "other", 5 ) == 0 );
    seen = shr_map_changes( ro );
    assert( shr_map_wake( ro ) == SH_OK );
    struct timespec none = { 0 };
    assert( shr_map_wait( ro, seen, &none ) == SH_OK );

    assert( shr_map_close( &ro ) == SH_OK );
    assert( shr_map_open_mode( &ro, "testmap", SM_READ_WRITE ) == SH_OK );
    assert( !shr_map_is_read_only( ro ) );
    assert( shr_map_close( &ro ) == SH_OK );

    free( buffer );
    assert( shr_map_destroy( &map ) == SH_OK );
}


// a field that cannot be stored, or a key too long to be hashed, is an argument
// that is wrong, and nothing is stored
static void test_invalid_arguments( void ) {

    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t size = 0;
    uint8_t *key = (uint8_t*) "key";
    sh_vec_s good = { .type = SH_ASCII_T, .len = 5, .base = "value" };
    sh_vec_s bad[] = {
        { .type = SH_ASCII_T, .len = 5, .base = NULL },
        { .type = SH_ASCII_T, .len = 0, .base = "value" },
        { .type = 0, .len = 5, .base = "value" },
    };

    shm_unlink( "testargs" );
    assert( shr_map_create( &map, "testargs", 0 ) == SH_OK );
    assert( shr_map_add( map, key, 3, "first", 5, &buffer, &size ).status == SH_OK );
    long token = shr_map_get( map, key, 3, &buffer, &size ).token;

    for ( int i = 0; i < 3; i++ ) {

        sh_vec_s two[ 2 ] = { good, bad[ i ] };
        // one field is stored as a plain value: only a length without bytes is wrong
        for ( int n = ( i == 0 ) ? 1 : 2; n <= 2; n++ ) {

            sh_vec_s *vec = ( n == 1 ) ? &bad[ i ] : two;
            assert( shr_map_addv( map, (uint8_t*) "new", 3, vec, n, SH_TUPLE_T, &buffer, &size ).status == SH_ERR_ARG );
            assert( shr_map_putv( map, key, 3, vec, n, SH_TUPLE_T, &buffer, &size ).status == SH_ERR_ARG );
            assert( shr_map_updatev( map, key, 3, vec, n, SH_TUPLE_T, &buffer, &size, token ).status == SH_ERR_ARG );
        }
    }

    size_t far = (size_t) INT_MAX + 1;
    assert( shr_map_add( map, key, far, "value", 5, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_addv( map, key, far, &good, 1, SH_TUPLE_T, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_put( map, key, far, "value", 5, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_putv( map, key, far, &good, 1, SH_TUPLE_T, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_update( map, key, far, "value", 5, &buffer, &size, token ).status == SH_ERR_ARG );
    assert( shr_map_updatev( map, key, far, &good, 1, SH_TUPLE_T, &buffer, &size, token ).status == SH_ERR_ARG );
    assert( shr_map_get( map, key, far, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_get_attr( map, key, far, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_get_select( map, key, far, 0, 0, 1, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_remove( map, key, far, &buffer, &size ).status == SH_ERR_ARG );
    assert( shr_map_delete( map, key, far, &buffer, &size, token ).status == SH_ERR_ARG );

    sm_item_s item = shr_map_get( map, key, 3, &buffer, &size );
    assert( item.status == SH_OK && item.token == token );
    assert( item.vlength == 5 && memcmp( item.value, "first", 5 ) == 0 );
    assert( shr_map_count( map ) == 1 );

    // an empty field on its own is an empty value
    assert( shr_map_addv( map, (uint8_t*) "none", 4, &bad[ 1 ], 1, SH_TUPLE_T, &buffer, &size ).status == SH_OK );
    item = shr_map_get( map, (uint8_t*) "none", 4, &buffer, &size );
    assert( item.status == SH_OK && item.vlength == 0 );

    // the fields that get_attr describes have no data, whatever the buffer held
    sh_vec_s fields[ 2 ] = { good, good };
    assert( shr_map_putv( map, (uint8_t*) "two", 3, fields, 2, SH_TUPLE_T, &buffer, &size ).status == SH_OK );
    for ( int n = 1; n <= 2; n++ ) {

        size = 256;
        buffer = realloc( buffer, size );
        memset( buffer, 0xff, size );
        item = shr_map_get_attr( map, ( n == 1 ) ? key : (uint8_t*) "two", 3, &buffer, &size );
        assert( item.status == SH_OK && item.vcount == n );
        for ( int i = 0; i < n; i++ ) {

            assert( item.vector[ i ].base == NULL && item.vector[ i ].len == 5 );
        }
    }

    free( buffer );
    assert( shr_map_destroy( &map ) == SH_OK );
}


// maps made at the same time have seeds of their own, and rand() goes on as
// the caller had it
static void test_seed( void ) {

    enum { MAPS = 8 };
    uint32_t seeds[ MAPS ];
    srand( 42 );
    int first = rand();
    int second = rand();
    srand( 42 );
    assert( rand() == first );

    for ( int i = 0; i < MAPS; i++ ) {

        shr_map_s *map = NULL;
        shm_unlink( "testseed" );
        assert( shr_map_create( &map, "testseed", 0 ) == SH_OK );
        seeds[ i ] = (uint32_t) ( (shr_base_s*) map )->current->array[ BASE + 2 ];
        assert( shr_map_destroy( &map ) == SH_OK );
    }

    assert( rand() == second );
    int same = 0;
    for ( int i = 1; i < MAPS; i++ ) {

        same += seeds[ i ] == seeds[ 0 ];
    }
    assert( same < MAPS - 1 );
}


#define SCANNED 15              // keys, which stay in one bucket
#define REWRITES 300000

static volatile bool rewriting;

static void *rewrite_values( void *arg ) {

    shr_map_s *map = arg;
    void *buffer = NULL;
    size_t size = 0;
    char key[ 32 ];
    char value[ 100 ];
    memset( value, 'v', sizeof(value) );

    for ( unsigned i = 0; i < REWRITES; i++ ) {

        sprintf( key, "some-key-%04d", i * 7 % SCANNED );
        assert( shr_map_put( map, (uint8_t*) key, 13, value, 20 + i % 80, &buffer, &size ).status == SH_OK );
    }

    free( buffer );
    rewriting = false;
    return NULL;
}

// A key may lie in the buffer that the call writes to, as the one that
// shr_map_scan gives does. Up to 0.21.10 a call that had to look again, as the
// value was replaced meanwhile, then looked for what it had copied over the key:
// a put added the key a second time, and a get said that it was not there.
static void test_key_in_buffer( void ) {

    shr_map_s *map = NULL;
    size_t size = 512;
    void *buffer = malloc( size );
    char key[ 32 ];

    shm_unlink( "testkeys" );
    assert( shr_map_create( &map, "testkeys", 0 ) == SH_OK );
    for ( int i = 0; i < SCANNED; i++ ) {

        sprintf( key, "some-key-%04d", i );
        assert( shr_map_add( map, (uint8_t*) key, 13, "v", 1, &buffer, &size ).status == SH_OK );
    }

    pthread_t writer;
    rewriting = true;
    assert( pthread_create( &writer, NULL, rewrite_values, map ) == 0 );

    while ( rewriting ) {

        uint64_t cursor = 0;
        sm_item_s item = shr_map_scan( map, &cursor, NULL, 0, 0, SM_SCAN_KEYS_ONLY, &buffer, &size );
        while ( item.status == SH_OK ) {

            item = shr_map_get( map, item.key, item.klength, &buffer, &size );
            assert( item.status == SH_OK );
            item = shr_map_scan( map, &cursor, NULL, 0, 0, SM_SCAN_KEYS_ONLY, &buffer, &size );
            if ( item.status == SH_OK ) {

                item = shr_map_put( map, item.key, item.klength, "wwww", 4, &buffer, &size );
                assert( item.status == SH_OK && item.vlength > 0 );
                item = shr_map_scan( map, &cursor, NULL, 0, 0, SM_SCAN_KEYS_ONLY, &buffer, &size );
            }
        }
        assert( shr_map_count( map ) == SCANNED );
    }

    assert( pthread_join( writer, NULL ) == 0 );
    free( buffer );
    assert( shr_map_destroy( &map ) == SH_OK );
}


int main( void ) {

    /*
        Test functions
    */
    test_create_error_paths();
    test_create_map();
    test_is_valid();

    // set up to test open and close

    shr_map_s *map;
    sh_status_e status = shr_map_create( &map, "testmap", 0 );
    assert( status == SH_OK );
    test_open_close();
    test_add_single_bucket();
    test_get_single_bucket();
    test_remove_single_bucket();
    test_addv_operation();
    test_get_attr_operation();
    test_add_bucket_overflow();
    test_get_select();
    test_put_bucket_overflow();
    test_remove_bucket_overflow();
    test_putv_operation();
    test_update_operation();
    test_updatev_operation();
    test_delete_operation();
    status = shr_map_destroy( &map );
    assert( status == SH_OK );
    status = shr_map_create( &map, "testmap", 4096 );
    assert( status == SH_OK );
    test_put_bucket_eviction();
    status = shr_map_destroy( &map );
    assert( status == SH_OK );
    test_fail_when_full();
    test_scan();
    test_notify();
    test_read_only();
    test_emptied_slots();
    test_evict_unmapped();
    test_count_too_low();
    test_invalid_arguments();
    test_seed();
    test_key_in_buffer();

    return 0;
}


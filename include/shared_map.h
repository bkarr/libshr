#ifndef SHARED_SM_H_
#define SHARED_SM_H_

#ifdef __cplusplus
extern "C" {
#endif

#include <stdbool.h>
#include <stdint.h>
#include <time.h>
#include <shared.h>

/*
    A handle may be used by any number of threads at once.  Close or destroy it
    only after every other thread has finished with it, and give each thread
    its own buffers.  While a thread is blocked in a wait, the handle keeps the
    old mappings it made as the shared memory grew (see README.md, "Threads and
    handles").
*/

typedef struct shr_map shr_map_s;


typedef struct  sm_item
{
    sh_status_e status;         // returned status
    long token;                 // state token
    sh_type_e type;             // data type
    size_t vlength;             // length of data being returned
    void *value;                // pointer to data value being returned
    void *buffer;               // pointer to data buffer
    size_t buf_size;            // size of buffer
    int vcount;                 // vector count
    sh_vec_s *vector;           // array of vectors
    void *key;                  // shr_map_scan: pointer to key, in the buffer
    size_t klength;             // shr_map_scan: length of key
} sm_item_s;


#define SM_SCAN_KEYS_ONLY   1   // shr_map_scan: return keys, types and lengths, not values


typedef enum
{
    SM_EVICT_WHEN_FULL = 0,     // at its size limit the map evicts the least recently written entries
    SM_FAIL_WHEN_FULL           // at its size limit adds and puts fail with SH_ERR_NOMEM
} sm_full_e;

typedef enum
{
    SM_READ_WRITE = 0,          // every call may be made
    SM_READ_ONLY                // calls that change the map fail with SH_ERR_ACCESS
} sm_open_e;

/*==============================================================================

    public function interface

==============================================================================*/


extern long shr_map_count(
    shr_map_s *map              // pointer to map struct -- not NULL
);


extern sh_status_e shr_map_create(
    shr_map_s **map,            // address of map struct pointer -- not NULL
    char const * const name,	// name of map as a null terminated string -- not NULL
    size_t max_size		        // max memory size limit of map allowed which will force LRU eviction
);


extern sh_status_e shr_map_create_mode(
    shr_map_s **map,            // address of map struct pointer -- not NULL
    char const * const name,	// name of map as a null terminated string -- not NULL
    size_t max_size,            // max memory size limit of map allowed, or 0 for none
    sm_full_e when_full         // what an add or put does when the map is full
);


extern sm_full_e shr_map_when_full(
    shr_map_s *map              // pointer to map struct -- not NULL
);


extern sh_status_e shr_map_open(
    shr_map_s **map,            // address of map struct pointer -- not NULL
    char const * const name		// name of map as a null terminated string -- not NULL
);


extern sh_status_e shr_map_open_mode(
    shr_map_s **map,            // address of map struct pointer -- not NULL
    char const * const name,    // name of map as a null terminated string -- not NULL
    sm_open_e mode              // SM_READ_WRITE or SM_READ_ONLY
);


extern bool shr_map_is_read_only(
    shr_map_s *map              // pointer to map struct -- not NULL
);


extern sh_status_e shr_map_close(
    shr_map_s **map				// address of map struct pointer -- not NULL
);


extern sm_item_s shr_map_delete(
    shr_map_s *map,             // pointer to map structure -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size,          // pointer to size of buffer -- not NULL
    long token                  // state token
);


extern sh_status_e shr_map_destroy(
    shr_map_s **map				// address of map struct pointer -- not NULL
);


extern sm_item_s shr_map_add(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    void *value,                // pointer to value -- not NULL
    size_t vlength,             // length of value -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sm_item_s shr_map_addv(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    sh_vec_s *vector,           // pointer to vector of items -- not NULL
    int vcnt,                   // count of vector array -- must be >= 1
    sh_type_e repr,             // type represented by vector
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern bool shr_map_is_valid(
    char const * const name     // name of map as a null terminated string -- not NULL
);


extern sm_item_s shr_map_get(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sm_item_s shr_map_get_select(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    int field,                  // ordinal of field to read -- greater than or equal to 0
    size_t offset,              // offset into field to read
    size_t length,              // length of max read length
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sm_item_s shr_map_get_attr(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sm_item_s shr_map_put(
    shr_map_s *map,			    // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    void *value,                // pointer to value -- not NULL
    size_t vlength,             // length of value -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sm_item_s shr_map_putv(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    sh_vec_s *vector,           // pointer to vector of items -- not NULL
    int vcnt,                   // count of vector array -- must be >= 1
    sh_type_e repr,             // type represented by vector
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sm_item_s shr_map_remove(
    shr_map_s *map,			    // pointer to map structure -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sm_item_s shr_map_scan(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint64_t *cursor,           // scan position: 0 to start, 0 again when finished -- not NULL
    uint8_t *prefix,            // only keys beginning with this, or NULL for all
    size_t plength,             // length of prefix, 0 for all
    long after_token,           // only entries whose token is greater, 0 for all
    int flags,                  // 0 or SM_SCAN_KEYS_ONLY
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern long shr_map_changes(
    shr_map_s *map              // pointer to map struct -- not NULL
);


extern long shr_map_mark(
    shr_map_s *map              // pointer to map struct -- not NULL
);


extern sh_status_e shr_map_wait(
    shr_map_s *map,             // pointer to map struct -- not NULL
    long seen,                  // count returned by shr_map_changes
    struct timespec *timeout    // relative time limit, or NULL for none
);


extern sh_status_e shr_map_wake(
    shr_map_s *map              // pointer to map struct -- not NULL
);


extern sm_item_s shr_map_update(
    shr_map_s *map,			    // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    void *value,                // pointer to value -- not NULL
    size_t vlength,             // length of value -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size,          // pointer to size of buffer -- not NULL
    long token                  // state token
);


extern sm_item_s shr_map_updatev(
    shr_map_s *map,             // pointer to map struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0, at most INT_MAX
    sh_vec_s *vector,           // pointer to vector of items -- not NULL
    int vcnt,                   // count of vector array -- must be >= 1
    sh_type_e repr,             // type represented by vector
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size,          // pointer to size of buffer -- not NULL
    long token                  // state token
);


#ifdef __cplusplus
}

#endif


#endif // SHARED_SM_H_

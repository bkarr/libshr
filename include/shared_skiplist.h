#ifndef SHARED_SL_H_
#define SHARED_SL_H_

#ifdef __cplusplus
extern "C" {
#endif

#include <stdbool.h>
#include <stdint.h>
#include <shared.h>

/*
    A handle may be used by any number of threads at once.  Close or destroy it
    only after every other thread has finished with it, and give each thread
    its own buffers (see README.md, "Threads and handles").

    Keys are byte strings, ordered as memcmp orders them, a shorter key before
    a longer one that starts with it.  Integer keys order numerically when
    stored big-endian.
*/

typedef struct shr_sl shr_sl_s;


typedef struct  sl_item
{
    sh_status_e status;         // returned status
    long token;                 // state token of the value returned
    size_t vlength;             // length of data being returned
    void *value;                // pointer to data value being returned
    void *key;                  // shr_sl_next, shr_sl_pop: pointer to key, in the buffer
    size_t klength;             // shr_sl_next, shr_sl_pop: length of key
    void *buffer;               // pointer to data buffer
    size_t buf_size;            // size of buffer
} sl_item_s;


#define SL_INCLUSIVE    1       // shr_sl_next: the key itself, if present, is the first returned
#define SL_KEYS_ONLY    2       // shr_sl_next: return keys and value lengths, not values


typedef enum
{
    SL_FAIL_WHEN_FULL = 0,      // at its size limit adds and puts fail with SH_ERR_NOMEM
    SL_EVICT_LOW,               // at its size limit the smallest key is evicted
    SL_EVICT_HIGH               // at its size limit the largest key is evicted
} sl_full_e;


typedef enum
{
    SL_LOW = 0,                 // the smallest key
    SL_HIGH                     // the largest key
} sl_end_e;


typedef enum
{
    SL_READ_WRITE = 0,          // every call may be made
    SL_READ_ONLY                // calls that change the skiplist fail with SH_ERR_ACCESS
} sl_open_e;


/*==============================================================================

    public function interface

==============================================================================*/


extern sh_status_e shr_sl_create(
    shr_sl_s **sl,              // address of skiplist struct pointer -- not NULL
    char const * const name,    // name of skiplist as a null terminated string -- not NULL
    size_t max_size,            // max memory size limit, or 0 for none
    sl_full_e when_full         // what an add or put does when the skiplist is full
);


extern sl_full_e shr_sl_when_full(
    shr_sl_s *sl                // pointer to skiplist struct -- not NULL
);


extern sh_status_e shr_sl_destroy(
    shr_sl_s **sl               // address of skiplist struct pointer -- not NULL
);


extern sh_status_e shr_sl_open(
    shr_sl_s **sl,              // address of skiplist struct pointer -- not NULL
    char const * const name     // name of skiplist as a null terminated string -- not NULL
);


extern sh_status_e shr_sl_open_mode(
    shr_sl_s **sl,              // address of skiplist struct pointer -- not NULL
    char const * const name,    // name of skiplist as a null terminated string -- not NULL
    sl_open_e mode              // SL_READ_WRITE or SL_READ_ONLY
);


extern bool shr_sl_is_read_only(
    shr_sl_s *sl                // pointer to skiplist struct -- not NULL
);


extern sh_status_e shr_sl_close(
    shr_sl_s **sl               // address of skiplist struct pointer -- not NULL
);


extern sh_status_e shr_sl_add(
    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void *value,                // pointer to value -- not NULL
    size_t vlength              // length of value -- greater than 0
);


extern sl_item_s shr_sl_put(
    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void *value,                // pointer to value -- not NULL
    size_t vlength,             // length of value -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sl_item_s shr_sl_get(
    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sl_item_s shr_sl_remove(
    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // pointer to key -- not NULL
    size_t klength,             // length of key -- greater than 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sl_item_s shr_sl_next(
    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    uint8_t *key,               // key to start after, or NULL for the first
    size_t klength,             // length of key, 0 if key is NULL
    int flags,                  // SL_INCLUSIVE, SL_KEYS_ONLY, or 0
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern sl_item_s shr_sl_pop(
    shr_sl_s *sl,               // pointer to skiplist struct -- not NULL
    sl_end_e end,               // SL_LOW or SL_HIGH
    void **buffer,              // address of buffer pointer -- not NULL
    size_t *buff_size           // pointer to size of buffer -- not NULL
);


extern long shr_sl_count(
    shr_sl_s *sl                // pointer to skiplist struct -- not NULL
);


extern bool shr_sl_is_valid(
    char const * const name     // name of skiplist as a null terminated string -- not NULL
);


#ifdef __cplusplus
}
#endif

#endif // SHARED_SL_H_

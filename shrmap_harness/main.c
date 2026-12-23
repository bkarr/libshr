/*
The MIT License (MIT)

Copyright (c) 2015 Bryan Karr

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

/*
    shrmap_harness -- multi-threaded stress test of shared_map

    Every thread opens the map for itself, as a separate process would, and
    works on the same set of keys: it adds, replaces, removes and reads keys
    chosen at random.  Each value is built from its key, so every value that
    comes back from the map, whether read, replaced or removed, can be checked.

    At the end the keys still present are counted three ways, which must
    agree: by reading every key, by the map's own count, and by the number
    of inserts less the number of removes that the threads saw succeed.

    With a size limit the map evicts entries when it is full, so the third
    count no longer applies and a call may run out of memory; the values and
    the other two counts are still checked.  With -f the map refuses adds
    and puts at its limit instead of evicting, so all three counts apply.
*/

#include <shared_map.h>

#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAPNAME "shrmap_harness"
#define MAX_VALUE 512
#define MIN_VALUE 16
#define STABLE 10       // with -s, every tenth key is added first and never removed

#define timespecsub(a, b, result)                           \
  do {                                                      \
    (result)->tv_sec = (a)->tv_sec - (b)->tv_sec;           \
    (result)->tv_nsec = (a)->tv_nsec - (b)->tv_nsec;        \
    if ((result)->tv_nsec < 0) {                            \
      --(result)->tv_sec;                                   \
      (result)->tv_nsec += 1000000000;                      \
    }                                                       \
  } while (0)

typedef struct tally {
    long inserts;       // adds and puts that created an entry
    long removes;       // removes that found an entry
    long nomem;         // calls refused for lack of memory
    long errors;        // wrong values and unexpected statuses
} tally_s;

static long thread_count;
static long key_count;
static long iterations;
static size_t max_size;
static bool one_handle;         // every thread uses the creator's handle
static bool fail_full;          // the map refuses at its limit rather than evicting
static bool scanning;           // a scanner thread runs alongside the workers
static bool watching;           // a watcher thread follows changes alongside the workers
static long *watched;           // per key: token the watcher was last returned
static long watch_rounds;       // its scans
static long watch_errors;       // wrong keys or values it was returned
static volatile int workers_done;
static shr_map_s *shared_handle;  // -1: the one handle every thread uses


// each thread opens its own handle, or with -1 uses the one shared handle
static sh_status_e open_map(shr_map_s **map)
{
    if (shared_handle != NULL) {
        *map = shared_handle;
        return SH_OK;
    }
    return shr_map_open(map, MAPNAME);
}


static void close_map(shr_map_s **map)
{
    if (shared_handle != NULL) {
        *map = NULL;
        return;
    }
    shr_map_close(map);
}
static long scans;              // full scans the scanner finished
static long scanned;            // entries it was returned
static long scan_dups;          // entries returned more than once in one scan
static long scan_errors;        // wrong keys or values, or stable keys missed
static pthread_barrier_t start_line;
static tally_s *tallies;


// fills value for key: a prefix naming the key, then a run of letters that
// depends on the key, the position and a salt kept in the first letter
static void make_value(

    char *value,
    long key,
    int length,
    unsigned salt

)   {

    int n = snprintf(value, MAX_VALUE + 1, "k%08ld:", key);
    for (int i = n; i < length; i++) {
        value[i] = 'a' + (key + salt + i) % 26;
    }
    if (length > n) {
        value[n] = 'a' + salt % 26;
    }
}


// true if value is one that make_value could have built for key
static int valid_value(

    const char *value,
    size_t length,
    long key

)   {

    char prefix[16];
    int n = snprintf(prefix, sizeof(prefix), "k%08ld:", key);
    if (value == NULL || length < (size_t)n || memcmp(value, prefix, n) != 0) {
        return 0;
    }
    if (length == (size_t)n) {
        return 1;
    }
    int salt = value[n] - 'a';
    if (salt < 0 || salt > 25) {
        return 0;
    }
    for (size_t i = n + 1; i < length; i++) {
        if (value[i] != 'a' + (key + salt + (long)i) % 26) {
            return 0;
        }
    }
    return 1;
}


static void *worker(void *arg)
{
    long id = (long)arg;
    tally_s *tally = &tallies[id];
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t size = 0;
    unsigned seed = (unsigned)(id * 7919 + 1);
    char key[32];
    char value[MAX_VALUE + 1];

    if (open_map(&map) != SH_OK) {
        fprintf(stderr, "thread %ld: unable to open map\n", id);
        tally->errors++;
        pthread_barrier_wait(&start_line);
        return NULL;
    }

    pthread_barrier_wait(&start_line);

    for (long i = 0; i < iterations; i++) {
        long k = rand_r(&seed) % key_count;
        int klen = snprintf(key, sizeof(key), "key-%ld", k);
        int op = rand_r(&seed) % 10;
        int vlen = MIN_VALUE + rand_r(&seed) % (MAX_VALUE - MIN_VALUE);
        sm_item_s item;

        if (op < 3) {

            make_value(value, k, vlen, rand_r(&seed));
            item = shr_map_add(map, (uint8_t*)key, klen, value, vlen, &buffer, &size);
            if (item.status == SH_OK) {
                tally->inserts++;
            } else if (item.status == SH_ERR_CONFLICT) {
                if (!valid_value(item.value, item.vlength, k)) {
                    tally->errors++;
                }
            } else if (item.status == SH_ERR_NOMEM && max_size) {
                tally->nomem++;
            } else {
                tally->errors++;
            }

        } else if (op < 5) {

            make_value(value, k, vlen, rand_r(&seed));
            item = shr_map_put(map, (uint8_t*)key, klen, value, vlen, &buffer, &size);
            if (item.status == SH_OK) {
                if (item.value == NULL) {
                    tally->inserts++;
                } else if (!valid_value(item.value, item.vlength, k)) {
                    tally->errors++;
                }
            } else if (item.status == SH_ERR_NOMEM && max_size) {
                tally->nomem++;
            } else {
                tally->errors++;
            }

        } else if (op < 7 && !(scanning && k % STABLE == 0)) {

            item = shr_map_remove(map, (uint8_t*)key, klen, &buffer, &size);
            if (item.status == SH_OK) {
                tally->removes++;
                if (!valid_value(item.value, item.vlength, k)) {
                    tally->errors++;
                }
            } else if (item.status != SH_ERR_NO_MATCH && item.status != SH_ERR_EMPTY) {
                tally->errors++;
            }

        } else {

            item = shr_map_get(map, (uint8_t*)key, klen, &buffer, &size);
            if (item.status == SH_OK) {
                if (!valid_value(item.value, item.vlength, k)) {
                    tally->errors++;
                }
            } else if (item.status != SH_ERR_NO_MATCH && item.status != SH_ERR_EMPTY) {
                tally->errors++;
            }
        }
    }

    free(buffer);
    close_map(&map);
    return NULL;
}


// scans the map again and again until the workers finish; every value must
// belong to its key, and, unless the map evicts, every stable key must be found
static void *scanner(void *arg)
{
    (void)arg;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t size = 0;
    int *seen = calloc(key_count, sizeof(int));
    bool stable_checked = (max_size == 0 || fail_full);

    if (seen == NULL || open_map(&map) != SH_OK) {
        fprintf(stderr, "scanner: unable to open map\n");
        scan_errors++;
        pthread_barrier_wait(&start_line);
        return NULL;
    }

    pthread_barrier_wait(&start_line);

    while (!__atomic_load_n(&workers_done, __ATOMIC_ACQUIRE) || scans == 0) {
        memset(seen, 0, key_count * sizeof(int));
        uint64_t cursor = 0;
        while (true) {
            sm_item_s item = shr_map_scan(map, &cursor, NULL, 0, 0, 0, &buffer, &size);
            if (item.status == SH_ERR_EMPTY) {
                break;
            }
            if (item.status != SH_OK) {
                scan_errors++;
                break;
            }
            char key[32] = {0};
            long k = -1;
            if (item.klength < sizeof(key)) {
                memcpy(key, item.key, item.klength);
                k = (strncmp(key, "key-", 4) == 0) ? atol(key + 4) : -1;
            }
            if (k < 0 || k >= key_count || !valid_value(item.value, item.vlength, k)) {
                scan_errors++;
                continue;
            }
            scanned++;
            if (seen[k]++) {
                scan_dups++;
            }
        }
        if (cursor != 0) {
            continue;
        }
        if (stable_checked) {
            for (long k = 0; k < key_count; k += STABLE) {
                if (!seen[k]) {
                    scan_errors++;
                }
            }
        }
        scans++;
    }

    free(seen);
    free(buffer);
    close_map(&map);
    return NULL;
}


// follows the map as the documented feed loop does: changes, mark, a scan
// of what was written after the last mark, then a wait; once the workers
// are done it makes one more round, which must leave it with the latest
// token of every key
static void *watcher(void *arg)
{
    (void)arg;
    shr_map_s *map = NULL;
    void *buffer = NULL;
    size_t size = 0;
    struct timespec limit = { .tv_sec = 0, .tv_nsec = 20000000 };

    if (open_map(&map) != SH_OK) {
        fprintf(stderr, "watcher: unable to open map\n");
        watch_errors++;
        pthread_barrier_wait(&start_line);
        return NULL;
    }

    pthread_barrier_wait(&start_line);

    long after = 0;
    bool last = false;
    while (true) {
        // read done before the round, so the round after it sees everything
        bool done = __atomic_load_n(&workers_done, __ATOMIC_ACQUIRE);
        long seen = shr_map_changes(map);
        long mark = shr_map_mark(map);
        uint64_t cursor = 0;
        while (true) {
            sm_item_s item = shr_map_scan(map, &cursor, NULL, 0, after, 0, &buffer, &size);
            if (item.status == SH_ERR_EMPTY) {
                break;
            }
            if (item.status != SH_OK) {
                watch_errors++;
                break;
            }
            char key[32] = {0};
            long k = -1;
            if (item.klength < sizeof(key)) {
                memcpy(key, item.key, item.klength);
                k = (strncmp(key, "key-", 4) == 0) ? atol(key + 4) : -1;
            }
            if (k < 0 || k >= key_count || !valid_value(item.value, item.vlength, k)) {
                watch_errors++;
                continue;
            }
            // the last returned, not the highest: a write draws its token
            // before it publishes, so of two writes of a key the one with
            // the lower token can take effect last
            watched[k] = item.token;
        }
        watch_rounds++;
        after = mark;
        if (last) {
            break;
        }
        last = done;
        if (!done) {
            shr_map_wait(map, seen, &limit);
        }
    }

    free(buffer);
    close_map(&map);
    return NULL;
}


static void usage(char *name)
{
    printf("%s [-1] [-f] [-s] [-w] <threads> <keys> <iterations per thread> [<max size>]\n\n", name);
    printf("  -1            every thread uses one handle, the one that created\n");
    printf("                the map, instead of opening its own\n");
    printf("  -f            with a max size, refuse adds and puts at the limit\n");
    printf("                instead of evicting, so inserts less removes is checked\n");
    printf("  -w            run a thread that follows changes with shr_map_changes,\n");
    printf("                shr_map_mark, shr_map_scan and shr_map_wait; at the end it\n");
    printf("                must hold the latest token of every key in the map\n");
    printf("  -s            add every tenth key first and never remove it, and run\n");
    printf("                a thread that scans the map repeatedly; each scan must\n");
    printf("                find all of those keys (unless the map evicts)\n");
    printf("  <threads>     threads working on the map at once\n");
    printf("  <keys>        distinct keys shared by all the threads\n");
    printf("  <iterations>  calls made by each thread\n");
    printf("  <max size>    optional memory limit in bytes, which makes the map\n");
    printf("                evict entries when it is full\n");
}


int main(int argc, char **argv)
{
    char *name = argv[0];
    while (argc > 1 && argv[1][0] == '-') {
        if (strcmp(argv[1], "-1") == 0) {
            one_handle = true;
        } else if (strcmp(argv[1], "-f") == 0) {
            fail_full = true;
        } else if (strcmp(argv[1], "-s") == 0) {
            scanning = true;
        } else if (strcmp(argv[1], "-w") == 0) {
            watching = true;
        } else {
            usage(name);
            return 1;
        }
        argc--;
        argv++;
    }

    if (argc < 4 || argc > 5) {
        usage(name);
        return 1;
    }

    thread_count = atol(argv[1]);
    key_count = atol(argv[2]);
    iterations = atol(argv[3]);
    max_size = (argc == 5) ? (size_t)atol(argv[4]) : 0;

    if (thread_count < 1 || key_count < 1 || iterations < 1) {
        usage(name);
        return 1;
    }

    shr_map_s *map = NULL;
    if (shr_map_open(&map, MAPNAME) == SH_OK) {
        shr_map_destroy(&map);      // left by a run that did not finish
    }
    if (shr_map_create_mode(&map, MAPNAME, max_size,
            fail_full ? SM_FAIL_WHEN_FULL : SM_EVICT_WHEN_FULL) != SH_OK) {
        fprintf(stderr, "%s: unable to create map\n", name);
        return 1;
    }
    if (one_handle) {
        shared_handle = map;
    }

    long preloaded = 0;
    if (scanning) {
        void *pbuf = NULL;
        size_t psize = 0;
        char key[32];
        char value[MAX_VALUE + 1];
        for (long k = 0; k < key_count; k += STABLE) {
            int klen = snprintf(key, sizeof(key), "key-%ld", k);
            make_value(value, k, MIN_VALUE, 0);
            if (shr_map_add(map, (uint8_t*)key, klen, value, MIN_VALUE, &pbuf, &psize).status
                    != SH_OK) {
                fprintf(stderr, "%s: unable to add stable keys\n", name);
                shr_map_destroy(&map);
                return 1;
            }
            preloaded++;
        }
        free(pbuf);
    }

    pthread_t scan_thread;
    pthread_t watch_thread;
    watched = calloc(key_count, sizeof(long));
    pthread_t *threads = calloc(thread_count, sizeof(pthread_t));
    tallies = calloc(thread_count, sizeof(tally_s));
    if (threads == NULL || tallies == NULL ||
        watched == NULL ||
        pthread_barrier_init(&start_line, NULL, thread_count + 1 + scanning + watching) != 0) {
        fprintf(stderr, "%s: unable to set up threads\n", name);
        shr_map_destroy(&map);
        return 1;
    }

    for (long i = 0; i < thread_count; i++) {
        if (pthread_create(&threads[i], NULL, worker, (void*)i) != 0) {
            fprintf(stderr, "%s: unable to start thread\n", name);
            shr_map_destroy(&map);
            return 1;
        }
    }

    if (watching && pthread_create(&watch_thread, NULL, watcher, NULL) != 0) {
        fprintf(stderr, "%s: unable to start watcher\n", name);
        shr_map_destroy(&map);
        return 1;
    }

    if (scanning && pthread_create(&scan_thread, NULL, scanner, NULL) != 0) {
        fprintf(stderr, "%s: unable to start scanner\n", name);
        shr_map_destroy(&map);
        return 1;
    }

    struct timespec start;
    struct timespec end;
    struct timespec diff;

    pthread_barrier_wait(&start_line);
    clock_gettime(CLOCK_REALTIME, &start);
    for (long i = 0; i < thread_count; i++) {
        pthread_join(threads[i], NULL);
    }
    clock_gettime(CLOCK_REALTIME, &end);
    __atomic_store_n(&workers_done, 1, __ATOMIC_RELEASE);
    if (scanning) {
        pthread_join(scan_thread, NULL);
    }
    if (watching) {
        shr_map_wake(map);      // so the watcher need not time out
        pthread_join(watch_thread, NULL);
    }

    tally_s total = {0};
    for (long i = 0; i < thread_count; i++) {
        total.inserts += tallies[i].inserts;
        total.removes += tallies[i].removes;
        total.nomem += tallies[i].nomem;
        total.errors += tallies[i].errors;
    }

    // read every key back
    void *buffer = NULL;
    size_t size = 0;
    char key[32];
    long present = 0;
    long stale = 0;
    for (long k = 0; k < key_count; k++) {
        int klen = snprintf(key, sizeof(key), "key-%ld", k);
        sm_item_s item = shr_map_get(map, (uint8_t*)key, klen, &buffer, &size);
        if (item.status == SH_OK) {
            present++;
            if (watching && watched[k] != item.token) {
                stale++;
            }
            if (!valid_value(item.value, item.vlength, k)) {
                total.errors++;
            }
        }
    }
    free(buffer);

    long count = shr_map_count(map);
    long expected = preloaded + total.inserts - total.removes;
    struct stat st = {0};
    stat("/dev/shm/" MAPNAME, &st);

    int ok = (total.errors == 0 && count == present && scan_errors == 0 &&
              watch_errors == 0 && stale == 0);
    if (watching) {
        printf("watch rounds=%ld keys behind=%ld watch errors=%ld\n",
            watch_rounds, stale, watch_errors);
    }
    if (scanning) {
        printf("scans=%ld entries returned=%ld returned twice=%ld scan errors=%ld%s\n",
            scans, scanned, scan_dups, scan_errors,
            (max_size == 0 || fail_full) ? "" : " (stable keys not checked: the map evicts)");
    }
    if (max_size == 0 || fail_full) {
        ok = ok && (expected == present);
        if (max_size) {
            ok = ok && ((size_t)st.st_size <= max_size);
            printf("out of memory=%ld\n", total.nomem);
        }
        printf("keys present=%ld count=%ld inserts-removes=%ld errors=%ld\n",
            present, count, expected, total.errors);
    } else {
        ok = ok && ((size_t)st.st_size <= max_size);
        printf("keys present=%ld count=%ld evicted=%ld out of memory=%ld errors=%ld\n",
            present, count, expected - present, total.nomem, total.errors);
    }
    printf("map size=%ld bytes\n", (long)st.st_size);

    timespecsub(&end, &start, &diff);
    double seconds = diff.tv_sec + diff.tv_nsec / 1e9;
    printf("time:  %lu.%04lu\n", diff.tv_sec, diff.tv_nsec / 100000);
    if (seconds > 0) {
        printf("rate:  %.0f calls per second\n", thread_count * iterations / seconds);
    }
    printf("%s\n", ok ? "PASSED" : "FAILED");

    shr_map_destroy(&map);
    return ok ? 0 : 1;
}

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

/*
    shrsl_harness -- multi-threaded stress test of shared_skiplist

    Every thread opens the skiplist for itself, as a separate process would,
    and works on the same set of keys: it adds, replaces, removes and reads
    keys chosen at random, and with -p pops the smallest or largest key.
    Keys are "key-" and a number of 8 digits, so most keys share their first
    8 bytes and comparisons read the key from its pair.  Each value is built
    from its key, so every value that comes back can be checked.

    At the end the keys still present are counted four ways, which must
    agree: by reading every key, by walking the list in order, by the
    skiplist's own count, and by the number of inserts less the number of
    removes that the threads saw succeed.  The walk must return the keys in
    increasing order.

    With a size limit the skiplist evicts keys when it is full, so the last
    count no longer applies, and a call may be refused; the values and the
    other counts are still checked.  With -f it refuses adds and puts at its
    limit instead of evicting, so all four counts apply.
*/

#include <shared_skiplist.h>

#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define SLNAME "shrsl_harness"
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
    long inserts;       // adds and puts that created a key
    long removes;       // removes and pops that took a key
    long nomem;         // calls refused for lack of memory
    long refused;       // calls refused because the key would be evicted first
    long errors;        // wrong values and unexpected statuses
} tally_s;

static long thread_count;
static long key_count;
static long iterations;
static size_t max_size;
static sl_full_e when_full = SL_EVICT_LOW;
static bool one_handle;         // every thread uses the creator's handle
static bool popping;            // workers also pop
static bool scanning;           // a scanner thread runs alongside the workers
static volatile int workers_done;
static shr_sl_s *shared_handle; // -1: the one handle every thread uses
static long scans;              // full walks the scanner finished
static long scanned;            // keys it was returned
static long scan_errors;        // wrong values, keys out of order, stable keys missed
static pthread_barrier_t start_line;
static tally_s *tallies;


// each thread opens its own handle, or with -1 uses the one shared handle
static sh_status_e open_sl(shr_sl_s **sl)
{
    if (shared_handle != NULL) {
        *sl = shared_handle;
        return SH_OK;
    }
    return shr_sl_open(sl, SLNAME);
}


static void close_sl(shr_sl_s **sl)
{
    if (shared_handle != NULL) {
        *sl = NULL;
        return;
    }
    shr_sl_close(sl);
}


static int make_key(char *key, long k)
{
    return snprintf(key, 32, "key-%08ld", k);
}


// the number of a key, or -1 if it is not one make_key builds
static long key_number(const void *key, size_t klength)
{
    char text[32] = {0};
    if (key == NULL || klength != 12) {
        return -1;
    }
    memcpy(text, key, klength);
    if (strncmp(text, "key-", 4) != 0) {
        return -1;
    }
    long k = atol(text + 4);
    return (k >= 0 && k < key_count) ? k : -1;
}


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


// a refusal that the size limit allows
static bool limited(tally_s *tally, sh_status_e status)
{
    if (status == SH_ERR_NOMEM && max_size) {
        tally->nomem++;
        return true;
    }
    if (status == SH_ERR_LIMIT && max_size && when_full != SL_FAIL_WHEN_FULL) {
        tally->refused++;
        return true;
    }
    return false;
}


static void *worker(void *arg)
{
    long id = (long)arg;
    tally_s *tally = &tallies[id];
    shr_sl_s *sl = NULL;
    void *buffer = NULL;
    size_t size = 0;
    unsigned seed = (unsigned)(id * 7919 + 1);
    char key[32];
    char value[MAX_VALUE + 1];

    if (open_sl(&sl) != SH_OK) {
        fprintf(stderr, "thread %ld: unable to open skiplist\n", id);
        tally->errors++;
        pthread_barrier_wait(&start_line);
        return NULL;
    }

    pthread_barrier_wait(&start_line);

    for (long i = 0; i < iterations; i++) {
        long k = rand_r(&seed) % key_count;
        int klen = make_key(key, k);
        int op = rand_r(&seed) % 10;
        int vlen = MIN_VALUE + rand_r(&seed) % (MAX_VALUE - MIN_VALUE);
        sh_status_e status;
        sl_item_s item;

        if (op < 3) {

            make_value(value, k, vlen, rand_r(&seed));
            status = shr_sl_add(sl, (uint8_t*)key, klen, value, vlen);
            if (status == SH_OK) {
                tally->inserts++;
            } else if (status != SH_ERR_CONFLICT && !limited(tally, status)) {
                tally->errors++;
            }

        } else if (op < 5) {

            make_value(value, k, vlen, rand_r(&seed));
            item = shr_sl_put(sl, (uint8_t*)key, klen, value, vlen, &buffer, &size);
            if (item.status == SH_OK) {
                if (item.value == NULL) {
                    tally->inserts++;
                } else if (!valid_value(item.value, item.vlength, k)) {
                    tally->errors++;
                }
            } else if (!limited(tally, item.status)) {
                tally->errors++;
            }

        } else if (op < 7 && !(scanning && k % STABLE == 0)) {

            item = shr_sl_remove(sl, (uint8_t*)key, klen, &buffer, &size);
            if (item.status == SH_OK) {
                tally->removes++;
                if (!valid_value(item.value, item.vlength, k)) {
                    tally->errors++;
                }
            } else if (item.status != SH_ERR_NO_MATCH) {
                tally->errors++;
            }

        } else if (op == 7 && popping && !scanning) {

            item = shr_sl_pop(sl, (rand_r(&seed) & 1) ? SL_LOW : SL_HIGH, &buffer, &size);
            if (item.status == SH_OK) {
                tally->removes++;
                long pk = key_number(item.key, item.klength);
                if (pk < 0 || !valid_value(item.value, item.vlength, pk)) {
                    tally->errors++;
                }
            } else if (item.status != SH_ERR_EMPTY) {
                tally->errors++;
            }

        } else {

            item = shr_sl_get(sl, (uint8_t*)key, klen, &buffer, &size);
            if (item.status == SH_OK) {
                if (!valid_value(item.value, item.vlength, k)) {
                    tally->errors++;
                }
            } else if (item.status != SH_ERR_NO_MATCH) {
                tally->errors++;
            }
        }
    }

    free(buffer);
    close_sl(&sl);
    return NULL;
}


// walks the skiplist again and again until the workers finish; keys must
// rise, every value must belong to its key, and, unless the skiplist
// evicts, every stable key must be found
static void *scanner(void *arg)
{
    (void)arg;
    shr_sl_s *sl = NULL;
    void *buffer = NULL;
    size_t size = 0;
    char *seen = calloc(key_count, 1);
    bool stable_checked = (max_size == 0 || when_full == SL_FAIL_WHEN_FULL);

    if (seen == NULL || open_sl(&sl) != SH_OK) {
        fprintf(stderr, "scanner: unable to open skiplist\n");
        scan_errors++;
        pthread_barrier_wait(&start_line);
        return NULL;
    }

    pthread_barrier_wait(&start_line);

    while (!__atomic_load_n(&workers_done, __ATOMIC_ACQUIRE) || scans == 0) {
        memset(seen, 0, key_count);
        long last = -1;
        char at[32];
        size_t atlen = 0;
        while (true) {
            sl_item_s item = shr_sl_next(sl, atlen ? (uint8_t*)at : NULL, atlen, 0,
                                         &buffer, &size);
            if (item.status == SH_ERR_EMPTY) {
                break;
            }
            long k = (item.status == SH_OK) ? key_number(item.key, item.klength) : -1;
            if (k < 0 || k <= last || !valid_value(item.value, item.vlength, k)) {
                scan_errors++;
                break;
            }
            last = k;
            seen[k] = 1;
            scanned++;
            atlen = item.klength;
            memcpy(at, item.key, atlen);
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
    close_sl(&sl);
    return NULL;
}


static void usage(char *name)
{
    printf("%s [-1] [-f|-h] [-p] [-s] <threads> <keys> <iterations per thread> [<max size>]\n\n", name);
    printf("  -1            every thread uses one handle, the one that created\n");
    printf("                the skiplist, instead of opening its own\n");
    printf("  -f            with a max size, refuse adds and puts at the limit\n");
    printf("                instead of evicting, so inserts less removes is checked\n");
    printf("  -h            with a max size, evict the largest key, not the smallest\n");
    printf("  -p            workers also pop the smallest or largest key\n");
    printf("  -s            add every tenth key first and never remove it, and run\n");
    printf("                a thread that walks the skiplist repeatedly; each walk\n");
    printf("                must find all of those keys (unless it evicts)\n");
    printf("  <threads>     threads working on the skiplist at once\n");
    printf("  <keys>        distinct keys shared by all the threads\n");
    printf("  <iterations>  calls made by each thread\n");
    printf("  <max size>    optional memory limit in bytes, which makes the\n");
    printf("                skiplist evict keys when it is full\n");
}


int main(int argc, char **argv)
{
    char *name = argv[0];
    while (argc > 1 && argv[1][0] == '-') {
        if (strcmp(argv[1], "-1") == 0) {
            one_handle = true;
        } else if (strcmp(argv[1], "-f") == 0) {
            when_full = SL_FAIL_WHEN_FULL;
        } else if (strcmp(argv[1], "-h") == 0) {
            when_full = SL_EVICT_HIGH;
        } else if (strcmp(argv[1], "-p") == 0) {
            popping = true;
        } else if (strcmp(argv[1], "-s") == 0) {
            scanning = true;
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

    if (thread_count < 1 || key_count < 1 || key_count > 100000000 || iterations < 1) {
        usage(name);
        return 1;
    }

    shr_sl_s *sl = NULL;
    if (shr_sl_open(&sl, SLNAME) == SH_OK) {
        shr_sl_destroy(&sl);        // left by a run that did not finish
    }
    if (shr_sl_create(&sl, SLNAME, max_size, when_full) != SH_OK) {
        fprintf(stderr, "%s: unable to create skiplist\n", name);
        return 1;
    }
    if (one_handle) {
        shared_handle = sl;
    }

    long preloaded = 0;
    if (scanning) {
        char key[32];
        char value[MAX_VALUE + 1];
        for (long k = 0; k < key_count; k += STABLE) {
            int klen = make_key(key, k);
            make_value(value, k, MIN_VALUE, 0);
            if (shr_sl_add(sl, (uint8_t*)key, klen, value, MIN_VALUE) != SH_OK) {
                fprintf(stderr, "%s: unable to add stable keys\n", name);
                shr_sl_destroy(&sl);
                return 1;
            }
            preloaded++;
        }
    }

    pthread_t scan_thread;
    pthread_t *threads = calloc(thread_count, sizeof(pthread_t));
    tallies = calloc(thread_count, sizeof(tally_s));
    if (threads == NULL || tallies == NULL ||
        pthread_barrier_init(&start_line, NULL, thread_count + 1 + scanning) != 0) {
        fprintf(stderr, "%s: unable to set up threads\n", name);
        shr_sl_destroy(&sl);
        return 1;
    }

    for (long i = 0; i < thread_count; i++) {
        if (pthread_create(&threads[i], NULL, worker, (void*)i) != 0) {
            fprintf(stderr, "%s: unable to start thread\n", name);
            shr_sl_destroy(&sl);
            return 1;
        }
    }

    if (scanning && pthread_create(&scan_thread, NULL, scanner, NULL) != 0) {
        fprintf(stderr, "%s: unable to start scanner\n", name);
        shr_sl_destroy(&sl);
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

    tally_s total = {0};
    for (long i = 0; i < thread_count; i++) {
        total.inserts += tallies[i].inserts;
        total.removes += tallies[i].removes;
        total.nomem += tallies[i].nomem;
        total.refused += tallies[i].refused;
        total.errors += tallies[i].errors;
    }

    // read every key back
    void *buffer = NULL;
    size_t size = 0;
    char key[32];
    long present = 0;
    for (long k = 0; k < key_count; k++) {
        int klen = make_key(key, k);
        sl_item_s item = shr_sl_get(sl, (uint8_t*)key, klen, &buffer, &size);
        if (item.status == SH_OK) {
            present++;
            if (!valid_value(item.value, item.vlength, k)) {
                total.errors++;
            }
        } else if (item.status != SH_ERR_NO_MATCH) {
            total.errors++;
        }
    }

    // and walk them in order
    long walked = 0;
    long last = -1;
    sl_item_s item = shr_sl_next(sl, NULL, 0, 0, &buffer, &size);
    while (item.status == SH_OK) {
        long k = key_number(item.key, item.klength);
        if (k <= last || !valid_value(item.value, item.vlength, k)) {
            total.errors++;
            break;
        }
        last = k;
        walked++;
        memcpy(key, item.key, item.klength);
        item = shr_sl_next(sl, (uint8_t*)key, item.klength, 0, &buffer, &size);
    }
    if (item.status != SH_OK && item.status != SH_ERR_EMPTY) {
        total.errors++;
    }
    free(buffer);

    long count = shr_sl_count(sl);
    long expected = preloaded + total.inserts - total.removes;
    bool evicts = (max_size != 0 && when_full != SL_FAIL_WHEN_FULL);
    struct stat st = {0};
    stat("/dev/shm/" SLNAME, &st);

    int ok = (total.errors == 0 && count == present && walked == present && scan_errors == 0);
    if (scanning) {
        printf("walks=%ld keys returned=%ld scan errors=%ld%s\n",
            scans, scanned, scan_errors,
            evicts ? " (stable keys not checked: the skiplist evicts)" : "");
    }
    if (!evicts) {
        ok = ok && (expected == present);
        if (max_size) {
            ok = ok && ((size_t)st.st_size <= max_size);
            printf("out of memory=%ld\n", total.nomem);
        }
        printf("keys present=%ld walked=%ld count=%ld inserts-removes=%ld errors=%ld\n",
            present, walked, count, expected, total.errors);
    } else {
        ok = ok && ((size_t)st.st_size <= max_size);
        printf("keys present=%ld walked=%ld count=%ld evicted=%ld refused=%ld out of memory=%ld errors=%ld\n",
            present, walked, count, expected - present, total.refused, total.nomem, total.errors);
    }
    printf("skiplist size=%ld bytes\n", (long)st.st_size);

    timespecsub(&end, &start, &diff);
    double seconds = diff.tv_sec + diff.tv_nsec / 1e9;
    printf("time:  %lu.%04lu\n", diff.tv_sec, diff.tv_nsec / 100000);
    if (seconds > 0) {
        printf("rate:  %.0f calls per second\n", thread_count * iterations / seconds);
    }
    printf("%s\n", ok ? "PASSED" : "FAILED");

    shr_sl_destroy(&sl);
    return ok ? 0 : 1;
}

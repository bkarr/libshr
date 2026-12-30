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

#define _GNU_SOURCE
#include <shared_q.h>

#include <assert.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdbool.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <syscall.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/times.h>
#include <time.h>
#include <unistd.h>
#include <stdio.h>

#define GETTID() (syscall(__NR_gettid))

# define timespecsub(a, b, result)                                            \
  do {                                                                        \
    (result)->tv_sec = (a)->tv_sec - (b)->tv_sec;                             \
    (result)->tv_nsec = (a)->tv_nsec - (b)->tv_nsec;                          \
    if ((result)->tv_nsec < 0) {                                              \
      --(result)->tv_sec;                                                     \
      (result)->tv_nsec += 1000000000;                                        \
    }                                                                         \
  } while (0)

#define AAF __sync_add_and_fetch
#define DEFAULT_SIZE 32
#define QNAME "testq"

typedef struct proc_item pitem_t;
typedef void *(*thread_task_t)(void *);

struct proc_item
{
    int aff;
    int process;
    int id;
};

static long iterations;
static volatile unsigned long input = 0;
static volatile unsigned long output = 0;
static volatile unsigned long verif = 0;
static shr_q_s *queue;
static int waiting = 0;
static long msg_size = DEFAULT_SIZE;
static pthread_cond_t cond = PTHREAD_COND_INITIALIZER;

/*
    -p: a peeker thread calls shr_q_head while the others run. Consumers record
    each item they remove, with a removal sequence number drawn after the
    remove; the peeker records each id it sees, with the sequence number before
    its call. At the end every id peeked must be of an item removed, with the
    same added time, and not one whose removal was numbered before the peek
    began.
*/
typedef struct rec
{
    long uid;
    long sec;
    long nsec;
    long seq;
} rec_t;

static bool peek = false;
static bool lifo = false;           // -l: see validate_drainer
static bool one_handle = false;     // -1: every thread uses the creator's handle
static volatile bool workers_done = false;
static volatile unsigned long removed_seq = 0;
static rec_t *removals;                 // one per item removed
static volatile unsigned long nremovals = 0;
static rec_t *peeks;
static long npeeks = 0;
static long empties = 0;
#define MAX_PEEKS 4000000
static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;


static int wait(
) {
    int rc = pthread_mutex_lock(&mutex);
    if (rc) {
        return rc;
    }
    waiting++;
    rc = pthread_cond_wait(&cond, &mutex);
    if (rc) {
        return rc;
    }
    waiting--;
    pthread_mutex_unlock(&mutex);
    return rc;
}


void *validate_producer(
    void *arg
)   {
    cpu_set_t set;
    int i = 0;
    int id = (long)arg;
    int sys_cpu_count = sysconf(_SC_NPROCESSORS_ONLN);
    int cpu = id % sys_cpu_count;
    unsigned long *ptr;
    unsigned long total = 0;
    CPU_ZERO(&set);
    CPU_SET(cpu, &set);

    if (sched_setaffinity(GETTID(), sizeof(cpu_set_t), &set) < 0) {
        fprintf(stderr, "setting cpu affinity for producer failed errno:%i\n",
            errno);
        exit(1);
    }


    shr_q_s *q = queue;
    if (!one_handle) {
        q = NULL;
        sh_status_e status = shr_q_open(&q, QNAME, SQ_WRITE_ONLY);
        assert(status == SH_OK);
    }
    assert(wait() == 0);
    ptr = (unsigned long *)malloc(msg_size);
    assert(ptr);
    for (i = 0; i < iterations; ++i) {
        *ptr = AAF(&input, 1);
        total += *ptr;
        while (shr_q_add(q, (void *)ptr, msg_size) != SH_OK)
            printf("add failed\n");
    }
    free(ptr);
    AAF(&verif, total);
    if (!one_handle) {
        shr_q_close(&q);
    }
    return NULL;
}

void *validate_consumer(
    void *arg
)   {
    cpu_set_t set;
    int i = 0;
    int id = (long)arg;
    int sys_cpu_count = sysconf(_SC_NPROCESSORS_ONLN);
    int cpu = id % sys_cpu_count;
    unsigned long *ptr = 0;
    unsigned long total = 0;
    CPU_ZERO(&set);
    CPU_SET(cpu, &set);

    if (sched_setaffinity(GETTID(), sizeof(cpu_set_t), &set) < 0) {
        fprintf(stderr, "setting cpu affinity for consumer failed errno:%i\n",
            errno);
        exit(1);
    }


    shr_q_s *q = queue;
    if (!one_handle) {
        q = NULL;
        sh_status_e status = shr_q_open(&q, QNAME, SQ_READ_ONLY);
        assert(status == SH_OK);
    }
    assert(wait() == 0);
    for (i = 0; i < iterations; ++i) {
        sq_item_s item = {.status = SH_ERR_EMPTY};
        while (item.status != SH_OK) {
            item = shr_q_remove(q, &item.buffer, &item.buf_size);
            if (item.status != SH_OK && item.status != SH_ERR_EMPTY)
                printf("remove failed %i\n", errno);
        }
        assert(item.value);
        if (peek) {
            long *hdr = (long *)item.timestamp;
            unsigned long n = AAF(&nremovals, 1) - 1;
            removals[n] = (rec_t){ .uid = hdr[2], .sec = hdr[0], .nsec = hdr[1],
                                   .seq = AAF(&removed_seq, 1) };
        }
        ptr = item.value;
        if (ptr) {
            total += *ptr;
            ptr = 0;
        }
    }
    AAF(&output, total);
    if (!one_handle) {
        shr_q_close(&q);
    }
    return NULL;
}


void *validate_peeker(
    void *arg
)   {
    (void)arg;
    shr_q_s *q = queue;
    sh_status_e status;
    if (!one_handle) {
        q = NULL;
        status = shr_q_open(&q, QNAME, SQ_READ_ONLY);
        assert(status == SH_OK);
    }
    long repeats = 0;
    assert(wait() == 0);
    while (!workers_done) {
        struct timespec added;
        long id = 0;
        long seq = removed_seq;
        __sync_synchronize();
        status = shr_q_head(q, &added, &id);
        if (status == SH_ERR_EMPTY) {
            empties++;
            continue;
        }
        assert(status == SH_OK);
        // every change of id, and every 16th repeat
        bool changed = npeeks == 0 || peeks[npeeks - 1].uid != id;
        if (npeeks < MAX_PEEKS && (changed || (++repeats & 15) == 0)) {
            peeks[npeeks++] = (rec_t){ .uid = id, .sec = added.tv_sec,
                                       .nsec = added.tv_nsec, .seq = seq };
        }
    }
    if (!one_handle) {
        shr_q_close(&q);
    }
    return NULL;
}


/*
    -l: adaptive LIFO with a level of 1, so that all but the first item go on
    the stack. In each round every thread adds an item, and when all have, every
    thread removes until the queue is empty. With nobody adding, a remove that
    loses the race for the last item on the stack must notice that itself: one
    that does not goes round for ever.
*/
static pthread_barrier_t barrier;

void *validate_drainer(
    void *arg
)   {
    long id = (long)arg;
    shr_q_s *q = queue;
    void *buffer = NULL;
    size_t size = 0;
    unsigned long in = 0;
    unsigned long out = 0;
    if (!one_handle) {
        q = NULL;
        sh_status_e status = shr_q_open(&q, QNAME, SQ_READWRITE);
        assert(status == SH_OK);
    }
    for (long i = 0; i < iterations; i++) {
        long value = i * 1000 + id + 1;
        while (shr_q_add(q, &value, sizeof(value)) != SH_OK)
            printf("add failed\n");
        in += value;
        pthread_barrier_wait(&barrier);
        sq_item_s item;
        while ((item = shr_q_remove(q, &buffer, &size)).status == SH_OK) {
            out += *(long *)item.value;
        }
        if (item.status != SH_ERR_EMPTY)
            printf("remove failed %i\n", item.status);
        pthread_barrier_wait(&barrier);
    }
    free(buffer);
    AAF(&verif, in);
    AAF(&output, out);
    if (!one_handle) {
        shr_q_close(&q);
    }
    return NULL;
}


static int drain_together(
    int threads
)   {
    pthread_t *t = calloc(threads, sizeof(pthread_t));
    assert(t);
    assert(shr_q_level(queue, 1) == SH_OK);
    assert(shr_q_limit_lifo(queue, true) == SH_OK);
    assert(!pthread_barrier_init(&barrier, NULL, threads));
    for (long i = 0; i < threads; i++) {
        assert(!pthread_create(&t[i], NULL, validate_drainer, (void *)i));
    }
    for (int i = 0; i < threads; i++) {
        assert(!pthread_join(t[i], NULL));
    }
    free(t);
    printf("rounds=%li input=%lu output=%lu\n", iterations, verif, output);
    if (verif != output) {
        printf("FAILED: sums differ\n");
        return 1;
    }
    return 0;
}


static int by_uid(
    const void *a,
    const void *b
)   {
    long x = ((rec_t *)a)->uid;
    long y = ((rec_t *)b)->uid;
    return (x > y) - (x < y);
}


static int check_peeks(
    void
)   {
    long errors = 0;
    long changes = 0;
    qsort(removals, nremovals, sizeof(rec_t), by_uid);
    for (long i = 0; i < npeeks; i++) {
        rec_t *p = &peeks[i];
        rec_t *r = bsearch(p, removals, nremovals, sizeof(rec_t), by_uid);
        if (i > 0 && p->uid != peeks[i - 1].uid) {
            changes++;
        }
        if (r == NULL) {
            if (errors++ < 10) {
                printf("peek %li: id %li is not an item removed\n", i, p->uid);
            }
        } else if (r->sec != p->sec || r->nsec != p->nsec) {
            if (errors++ < 10) {
                printf("peek %li: id %li time differs from the item's\n", i, p->uid);
            }
        } else if (r->seq <= p->seq) {
            if (errors++ < 10) {
                printf("peek %li: id %li was removed (%li) before the peek (%li)\n",
                       i, p->uid, r->seq, p->seq);
            }
        }
    }
    printf("peeks=%li empty=%li changes=%li errors=%li\n", npeeks, empties, changes, errors);
    return errors == 0;
}


void validate_basic_queue(
    int limit
)   {
    sh_status_e result = SH_OK;
    pitem_t *pitem;
    shr_q_s *q;
    void *buffer = NULL;
    size_t size = 0;
    int i;
    int j;
    result = shr_q_create(&q, QNAME, limit, SQ_READWRITE);
    for (j = 0; j < 2 && !result; j++) {
        for (i = 0; i < limit; i++) {
            pitem = calloc(1, sizeof(pitem_t));
            if (pitem != NULL) {
                pitem->id = i + 1;
                result = shr_q_add(q, pitem, sizeof(pitem_t));
                if (result) {
                    printf("enqueue failed\n");
                } else {
                    printf("enqueue successful id: %i\n", pitem->id);
                }
            } else {
                printf("item create failed\n");
            }
        }

        for (i = 0; i < limit; i++) {
            pitem = NULL;
            sq_item_s item = shr_q_remove(q, (void**)&buffer, &size);
            if (item.status) {
                printf("queue remove failed\n");
            } else {
                pitem = item.value;
                if (pitem != NULL) {
                    printf("dequeue successful id: %i\n", pitem->id);
                } else {
                    printf("dequeue returned NULL\n");
                }
            }

        }
    }
    shr_q_destroy(&q);
}

static long parse_arg_to_long(
    char *string,
    int arg_no
)   {
    long result = 0;
    char *end;

    result = strtol(string, &end, 10);
    if (*string != '\0' && *end == '\0') {
        return result;
    }
    printf("argument %i is an invalid number\n", arg_no);
    exit(0);
}

int main(
    int argc,
    char **argv
)   {
    sh_status_e result = SH_OK;
    int i;
    int j;
    pthread_t *t;
    long thread_count;
    int cpu_count;
    int sys_cpu_count;
    int total;
    struct timespec start;
    struct timespec end;
    struct timespec diff;
    thread_task_t producer;
    thread_task_t consumer;
    struct timespec sleep = {0, 10000000};
    int rc;

    srandom(time(NULL));

    (void)remove("/dev/shm/testq");

    while (argc > 1 && (strcmp(argv[1], "-p") == 0 || strcmp(argv[1], "-l") == 0 ||
                        strcmp(argv[1], "-1") == 0)) {
        if (argv[1][1] == 'p') {
            peek = true;
        } else if (argv[1][1] == 'l') {
            lifo = true;
        } else {
            one_handle = true;
        }
        argv[1] = argv[0];
        argv++;
        argc--;
    }

    if (argc < 4 || argc > 5) {
        fprintf(stderr, "%s: [-1] [-l | -p] <ncpus> <nthreads> <iterations> [<size>]\n",
                argv[0]);
        return 1;
    }

    producer = validate_producer;
    consumer = validate_consumer;

    verif = 0;
    sys_cpu_count = sysconf(_SC_NPROCESSORS_ONLN);

    if (argc == 5) {
        msg_size = parse_arg_to_long(argv[4], 4);
    }
    iterations = parse_arg_to_long(argv[3], 3);
    thread_count = parse_arg_to_long(argv[2], 2);
    cpu_count = parse_arg_to_long(argv[1], 1);
    total = cpu_count * thread_count;
    if (cpu_count < 1) {
        fprintf(stderr, "%s: need at least 1 cpu\n", argv[0]);
        return 1;
    }
    if (cpu_count > sys_cpu_count) {
        fprintf(stderr, "%s: cannot exceed system cpu count\n", argv[0]);
        return 1;
    }
    if (thread_count < 1) {
        fprintf(stderr, "%s: need at least 1 thread\n", argv[0]);
        return 1;
    }
    if (total > 1 && total % 2) {
        fprintf(stderr, "%s: need an even number of threads\n", argv[0]);
        return 1;
    }

    if (cpu_count == 1 && thread_count == 1) {
        validate_basic_queue(iterations);
    } else {
        result = shr_q_create(&queue, QNAME, INT_MAX, SQ_READWRITE);
        if (result) {
            printf("unable to create queue, mutex, or cond\n");
        } else {
            if (lifo) {
                int failed = drain_together(total);
                shr_q_destroy(&queue);
                return failed;
            }
            t = (pthread_t *)calloc(total + 1, sizeof(pthread_t));
            if (peek) {
                removals = calloc(total / 2 * iterations, sizeof(rec_t));
                peeks = calloc(MAX_PEEKS, sizeof(rec_t));
                assert(removals && peeks);
                assert(!pthread_create(&t[total], NULL, validate_peeker, NULL));
            }
            for (i = 0; i < cpu_count; ++i) {
                for (j = 0; j < thread_count; j++) {
                    if (j % 2) {
                        assert(
                            !pthread_create(
                                &(t[(i * thread_count) + j]),
                                NULL,
                                (i % 2) ? producer : consumer,
                                (void*)((long)i)
                            )
                        );
                    } else {
                        assert(
                            !pthread_create(
                                &(t[(i * thread_count) + j]),
                                NULL,
                                (i % 2) ? consumer : producer,
                                (void*)((long)i)
                            )
                        );
                    }
                }
            }
            while (waiting < total + (peek ? 1 : 0))
                {};
            do {
                rc  = nanosleep(&sleep, &sleep);
            } while (rc < 0 && errno == EINTR);
            clock_gettime(CLOCK_REALTIME, &start);
            pthread_cond_broadcast(&cond);
            for (i = 0; i < total; ++i) {
                assert(!pthread_join(t[i], NULL));
            }
            clock_gettime(CLOCK_REALTIME, &end);
            workers_done = true;
            if (peek) {
                assert(!pthread_join(t[total], NULL));
            }
            printf("input SUM[0..%lu]=%lu output=%lu\n", input, verif, output);
            timespecsub(&end, &start, &diff);
            printf("time:  %lu.%04lu\n", diff.tv_sec, diff.tv_nsec / 100000);
            if (verif != output) {
                printf("FAILED: sums differ\n");
                shr_q_destroy(&queue);
                return 1;
            }
            if (peek && !check_peeks()) {
                printf("FAILED\n");
                shr_q_destroy(&queue);
                return 1;
            }
        }
        shr_q_destroy(&queue);
    }
    return 0;
}

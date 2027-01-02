/*
The MIT License (MIT)

Copyright (c) 2017 Bryan Karr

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
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <unistd.h>

#include "shared_int.h"

static void test_CAS(void)
{
    long original = 1;
    long prev = 1;
    long next = 2;
    assert(CAS(&original, &prev, next));
    assert(prev == 1);
    assert(original == 2);
    assert(!CAS(&original, &prev, next));
}


static void test_DWCAS(void)
{
    DWORD original = {.low = 1, .high = 2};
    DWORD prev = {.low = 1, .high = 2};
    DWORD next = {.low = 3, .high = 4};
    assert(DWCAS(&original, &prev, next));
    assert(prev.low == 1);
    assert(prev.high == 2);
    assert(original.low == 3);
    assert(original.high == 4);
    assert(!DWCAS(&original, &prev, next));
}

static void test_creation(void)
{
    shr_base_s *base = NULL;
    size_t size = 1;

    shm_unlink("basetest");
    assert(validate_name("basetest") == SH_OK);
    assert(validate_name(NULL) == SH_ERR_PATH);
    assert(validate_name("") == SH_ERR_PATH);
    assert(validate_existence("test", NULL) == SH_ERR_EXIST);
    assert(validate_existence("test", &size) == SH_ERR_EXIST);
    assert(size == 0);
    assert(create_base_object(&base, 0, "basetest", "test", 4, 1) == SH_ERR_ARG);
    assert(create_base_object(&base, sizeof(shr_base_s), NULL, "test", 4, 1) == SH_ERR_ARG);
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", NULL, 4, 1) == SH_ERR_ARG);
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 0, 1) == SH_ERR_ARG);
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    assert(base != NULL);
    assert(validate_existence("basetest", &size) == SH_OK);
    assert(size == PAGE_SIZE);
    assert(base->current != NULL);
    assert(base->prev == base->current);
    assert(base->current->array != NULL);
    assert(memcmp(base->current->array, "test", 4) == 0);
    assert(memcmp(base->name, "basetest", 8) == 0);
    assert(base->current->size == PAGE_SIZE);
    assert(base->current->slots == PAGE_SIZE >> SZ_SHIFT);
    discard_object(&base);
}


void test_expansion(void)
{
    shr_base_s *base = NULL;
    size_t size = 1;

    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    assert(validate_existence("basetest", &size) == SH_OK);
    assert(size == PAGE_SIZE);
    view_s view = expand(base, base->current, 1000);
    assert(view.status == SH_OK);
    assert(validate_existence("basetest", &size) == SH_OK);
    assert(size > PAGE_SIZE);
    discard_object(&base);
}


void test_flags(void)
{
    shr_base_s *base = NULL;
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    assert(base->current->array[FLAGS] == 0);
    assert(set_flag(base->current->array, 1));
    assert(base->current->array[FLAGS] == 1);
    assert(set_flag(base->current->array, 1) == false);
    assert(clear_flag(base->current->array, 1));
    assert(base->current->array[FLAGS] == 0);
    assert(clear_flag(base->current->array, 1) == false);
    discard_object(&base);
}


static void test_alloc_idx_slots(void)
{
    shr_base_s *base = NULL;
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    view_s view = alloc_idx_slots(base);
    assert(view.slot > 0);
    add_end(base, view.slot, FREE_TAIL);
    long first = view.slot;
    view = alloc_idx_slots(base);
    assert(view.slot > 0);
    add_end(base, view.slot, FREE_TAIL);
    view = alloc_idx_slots(base);
    assert(view.slot > 0);
    assert(view.slot == first);
    add_end(base, view.slot, FREE_TAIL);
    discard_object(&base);
}

// a process that read the free list's tail when the object was new must not be
// able to link a node to the first spare node once that is used again
static void test_first_spare_node(void)
{
    shr_base_s *base = NULL;
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    long *array = base->current->array;
    DWORD tail = { .low = array[FREE_TAIL], .high = array[FREE_TL_CNT] };
    long first = tail.low;
    view_s late = alloc_idx_slots(base);
    view_s view = alloc_idx_slots(base);
    assert(late.slot > 0 && view.slot > 0);
    add_end(base, view.slot, FREE_TAIL);
    view = alloc_idx_slots(base);
    assert(view.slot == first);
    array[first] = first;       // add_end is between its two stores
    DWORD after = { .low = late.slot, .high = 1000 };
    assert(!DWCAS((DWORD*) &array[first], &tail, after));
    assert(array[first] == first);
    discard_object(&base);
}

static void test_free_data_array4(long *array)
{
    sh_status_e status;
    long slot[4];
    shr_base_s *base = NULL;
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    view_s view = alloc_data_slots(base, array[0]);
    slot[0] = view.slot;
    assert(slot[0] > 0);
    view = alloc_data_slots(base, array[1]);
    slot[1] = view.slot;
    assert(slot[1] > 0);
    view = alloc_data_slots(base, array[2]);
    slot[2] = view.slot;
    assert(slot[2] > 0);
    view = alloc_data_slots(base, array[3]);
    slot[3] = view.slot;
    assert(slot[3] > 0);
    status = free_data_slots(base, slot[0]);
    assert(status == SH_OK);
    status = free_data_slots(base, slot[1]);
    assert(status == SH_OK);
    status = free_data_slots(base, slot[2]);
    assert(status == SH_OK);
    status = free_data_slots(base, slot[3]);
    assert(status == SH_OK);
    view = alloc_data_slots(base, array[0]);
    assert(view.slot == slot[0]);
    view = alloc_data_slots(base, array[1]);
    assert(view.slot == slot[1]);
    view = alloc_data_slots(base, array[2]);
    assert(view.slot == slot[2]);
    view = alloc_data_slots(base, array[3]);
    assert(view.slot == slot[3]);
    discard_object(&base);
}

static void test_free_data_slots(void)
{
    long test1[4] = {8, 16, 32, 64};
    test_free_data_array4(test1);
    long test2[4] = {64, 32, 16, 8};
    test_free_data_array4(test2);
    long test3[4] = {64, 16, 8, 32};
    test_free_data_array4(test3);
    long test4[4] = {64, 8, 32, 16};
    test_free_data_array4(test4);
    long test5[4] = {8, 64, 16, 32};
    test_free_data_array4(test5);
}

static shr_base_s *unopened_base(void)
{
    shr_base_s *base = calloc(1, sizeof(shr_base_s));
    assert(base != NULL);
    base->current = calloc(1, sizeof(extent_s));
    assert(base->current != NULL);
    base->prev = base->current;
    return base;
}

// a handle that has mapped less than there is frees a block beyond that, which
// another allocated: it must map it first (evict_oldest frees such a block)
static void test_free_beyond_extent(void)
{
    enum { SLOTS = 4096 };
    shr_base_s *base = NULL;
    shr_base_s *late = unopened_base();
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    assert(map_shared_memory(&late, "basetest", sizeof(shr_base_s)) == SH_OK);
    long mapped = late->current->slots;

    view_s view = alloc_data_slots(base, SLOTS);
    assert(view.slot > 0);
    view = alloc_data_slots(base, SLOTS);
    assert(view.slot >= mapped);
    assert(late->current->slots == mapped);
    long slot = view.slot;

    assert(free_data_slots(late, slot) == SH_OK);
    assert(late->current->slots > slot);
    view = alloc_data_slots(base, SLOTS);
    assert(view.slot == slot);

    // a slot that is in no block of the object is refused, not written to
    assert(free_data_slots(late, base->current->slots * 2) == SH_ERR_NOMEM);

    close_base(late);
    free(late);
    discard_object(&base);
}

static void test_first_fit_allocation(void)
{
    sh_status_e status;
    long biggest_slot = 0;
    long bigger_slot = 0;
    view_s view;
    shr_base_s *base = NULL;
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    view = alloc_data_slots(base, 64);
    biggest_slot = view.slot;
    assert(biggest_slot > 0);
    view = alloc_data_slots(base, 32);
    bigger_slot = view.slot;
    assert(bigger_slot > 0);
    status = free_data_slots(base, biggest_slot);
    assert(status == SH_OK);
    status = free_data_slots(base, bigger_slot);
    assert(status == SH_OK);
    view = alloc_data_slots(base, 20);
    assert(view.slot == bigger_slot);
    view = alloc_data_slots(base, 20);
    assert(view.slot == biggest_slot);
    discard_object(&base);
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    view = alloc_data_slots(base, 64);
    biggest_slot = view.slot;
    assert(biggest_slot > 0);
    view = alloc_data_slots(base, 32);
    bigger_slot = view.slot;
    assert(bigger_slot > 0);
    view = alloc_data_slots(base, 16);
    assert(view.slot != 0);
    status = free_data_slots(base, view.slot);
    assert(status == SH_OK);
    status = free_data_slots(base, biggest_slot);
    assert(status == SH_OK);
    status = free_data_slots(base, bigger_slot);
    assert(status == SH_OK);
    view = alloc_data_slots(base, 20);
    assert(view.slot == bigger_slot);
    assert(view.extent->array[view.slot] == 32);
    view = alloc_data_slots(base, 20);
    assert(view.slot == biggest_slot);
    assert(view.extent->array[view.slot] == 64);
    view = alloc_data_slots(base, 20);
    assert(view.extent->array[view.slot] == 32);
    view = alloc_data_slots(base, 20);
    assert(view.extent->array[view.slot] == 32);
    discard_object(&base);
}

static void test_large_data_allocation(void)
{
    sh_status_e status;
    long big_slot = 0;
    long bigger_slot = 0;
    long slot = 0;
    shr_base_s *base = NULL;
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    view_s view = alloc_data_slots(base, 4096 >> SZ_SHIFT);
    big_slot = view.slot;
    assert(big_slot > 0);
    status = free_data_slots(base, big_slot);
    assert(status == SH_OK);
    view = alloc_data_slots(base, 8192 >> SZ_SHIFT);
    bigger_slot = view.slot;
    assert(bigger_slot > 0);
    status = free_data_slots(base, bigger_slot);
    assert(status == SH_OK);
    view = alloc_data_slots(base, 4096 >> SZ_SHIFT);
    slot = view.slot;
    assert(slot > 0);
    assert(big_slot == slot);
    status = free_data_slots(base, big_slot);
    assert(status == SH_OK);
    view = alloc_data_slots(base, 8192 >> SZ_SHIFT);
    slot = view.slot;
    assert(slot > 0);
    assert(bigger_slot == slot);
    view = alloc_data_slots(base, 4096 >> SZ_SHIFT);
    slot = view.slot;
    assert(slot > 0);
    assert(big_slot == slot);
    discard_object(&base);
}

static void test_huge_data_allocation(void)
{
    // one slot more than 8 GB: its size class, 2^31 slots, needs a long
    shr_base_s *base = NULL;
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    init_data_allocator(base, BASE);
    base->current->array[MAX_SIZE] = 1 << 20;   // refused, so no memory is used
    long next = base->current->array[DATA_ALLOC];
    view_s view = alloc_data_slots(base, (1L << 30) + 1);
    assert(view.status == SH_ERR_NOMEM);
    assert(view.slot == 0);
    assert(base->current->array[DATA_ALLOC] == next);
    discard_object(&base);
}

static void test_allocation_up_to_limit(void)
{
    // 1024 slots that begin in the first page end in the third, so a limit of
    // three pages has room for them, and one of two has not
    for (int pages = 2; pages <= 3; pages++) {
        shr_base_s *base = NULL;
        shm_unlink("basetest");
        assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
        init_data_allocator(base, BASE);
        assert(base->current->size == PAGE_SIZE);
        base->current->array[MAX_SIZE] = pages * PAGE_SIZE;
        view_s view = alloc_data_slots(base, 1024);
        assert(view.status == (pages == 2 ? SH_ERR_NOMEM : SH_OK));
        assert(base->current->size == (pages == 2 ? 1 : 3) * PAGE_SIZE);
        discard_object(&base);
    }
}

// the lowest free descriptor: higher than before if one was not closed
static int next_fd(void)
{
    int fd = dup(1);
    assert(fd >= 0);
    close(fd);
    return fd;
}

// sets a soft limit, and returns what it was
static rlim_t soft_limit(int resource, rlim_t soft)
{
    struct rlimit limit;
    assert(getrlimit(resource, &limit) == 0);
    rlim_t old = limit.rlim_cur;
    limit.rlim_cur = soft;
    assert(setrlimit(resource, &limit) == 0);
    return old;
}

// Calls that fail give back all they hold. Memory not freed is only seen by
// LeakSanitizer (make checkasan), descriptors are counted here.
static void test_failures_release_all(void)
{
    shr_base_s *base = NULL;
    shr_base_s *other = NULL;
    int free_fd = next_fd();

    // the object is there, but cannot be opened
    shm_unlink("basetest");
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    other = unopened_base();
    rlim_t old = soft_limit(RLIMIT_NOFILE, 0);
    sh_status_e status = map_shared_memory(&other, "basetest", PAGE_SIZE);
    soft_limit(RLIMIT_NOFILE, old);
    assert(status == SH_ERR_SYS);
    assert(other == NULL);

    // unlinked by another handle: the second unlink fails
    other = unopened_base();
    assert(map_shared_memory(&other, "basetest", PAGE_SIZE) == SH_OK);
    discard_object(&base);
    assert(release_mapped_memory(&other) == SH_ERR_SYS);
    free(other);
    assert(next_fd() == free_fd);

    // it is opened, but cannot be mapped: its size field is 0
    int fd = shm_open("basetest", O_RDWR | O_CREAT | O_EXCL, FILE_MODE);
    assert(fd >= 0);
    assert(ftruncate(fd, PAGE_SIZE) == 0);
    close(fd);
    other = unopened_base();
    assert(map_shared_memory(&other, "basetest", PAGE_SIZE) == SH_ERR_ARG);
    assert(other == NULL);
    assert(next_fd() == free_fd);
    shm_unlink("basetest");

    // it is created, but cannot be given its size
    void (*handler)(int) = signal(SIGXFSZ, SIG_IGN);
    old = soft_limit(RLIMIT_FSIZE, 0);
    status = create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1);
    soft_limit(RLIMIT_FSIZE, old);
    signal(SIGXFSZ, handler);
    assert(status != SH_OK);
    assert(base == NULL);
    assert(next_fd() == free_fd);

    // descriptor 0 is closed like any other
    int saved = dup(0);
    close(0);
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    assert(base->fd == 0);
    discard_object(&base);
    assert(fcntl(0, F_GETFD) == -1);
    if (saved > 0) {
        assert(dup2(saved, 0) == 0);
        close(saved);
    }
}

static bool no_room = false;

// the linker sends every posix_fallocate here (see Makefile)
extern int __real_posix_fallocate(int fd, off_t offset, off_t len);
int __wrap_posix_fallocate(int fd, off_t offset, off_t len);
int __wrap_posix_fallocate(int fd, off_t offset, off_t len)
{
    return no_room ? ENOSPC : __real_posix_fallocate(fd, offset, len);
}

// An object is created only with memory of its own. Up to 0.21.10 it was given
// its size without any: with /dev/shm full the first store ended the process.
static void test_create_without_room(void)
{
    shr_base_s *base = NULL;
    int free_fd = next_fd();

    shm_unlink("basetest");
    no_room = true;
    sh_status_e status = create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1);
    no_room = false;
    assert(status == SH_ERR_NOMEM);
    assert(base == NULL);
    assert(next_fd() == free_fd);
    assert(shm_open("basetest", O_RDWR, FILE_MODE) == -1);

    // the memory is there from the start
    assert(create_base_object(&base, sizeof(shr_base_s), "basetest", "test", 4, 1) == SH_OK);
    struct stat st;
    assert(fstat(base->fd, &st) == 0);
    assert(st.st_size == PAGE_SIZE && st.st_blocks * 512 >= PAGE_SIZE);
    discard_object(&base);
}

int main(void)
{
	test_CAS();
	test_DWCAS();
    test_creation();
    test_expansion();
    test_flags();
    test_alloc_idx_slots();
    test_first_spare_node();
    test_free_data_slots();
    test_free_beyond_extent();
    test_first_fit_allocation();
    test_large_data_allocation();
    test_huge_data_allocation();
    test_allocation_up_to_limit();
    test_failures_release_all();
    test_create_without_room();

    return 0;
}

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

#include <shared_skiplist.h>

#include <ctype.h>
#include <dirent.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#define PERMIT "hikvx"
#define HEX_LINE_LEN 16
#define HEX_HDR_SPAN 256
#define SHR_OBJ_DIR "/dev/shm/"
#define FILE_MODE (S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
#define BUFFSIZE 256

typedef void (*cmd_f)(int argc, char *argv[], int index);

typedef struct modifiers {
    bool      help;
    bool      inclusive;
    bool      hex;
    bool      keys;
    bool      verbose;
} modifiers_s;

char *cmd_str[] = {
    "help",
    "create",
    "destroy",
    "list",
    "add",
    "put",
    "get",
    "remove",
    "next",
    "pop",
    "load",
    "dump"
};

typedef enum cmd_codes {
    HELP,
    CREATE,
    DESTROY,
    LIST,
    ADD,
    PUT,
    GET,
    REMOVE,
    NEXT,
    POP,
    LOAD,
    DUMP,
    CODE_MAX
} cmd_code_e;


void sharedsl_help_create()
{
    printf("sharedsl create <name> [<maxsize> [low|high|fail]]\n");
    printf("\n  --creates a named skiplist in shared memory\n");
    printf("\n  where:\n");
    printf("  <name>\t\tname of skiplist\n");
    printf("  <maxsize>\t\toptional memory limit in bytes, a multiple of 4096;\n");
    printf("\t\t\tdefaults to no limit\n");
    printf("  low|high|fail\t\twhat an add or put does at the limit: evict the\n");
    printf("\t\t\tsmallest key (the default), evict the largest key, or fail\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
}


void sharedsl_help_destroy()
{
    printf("sharedsl destroy <name>\n");
    printf("\n  --destroys a named skiplist in shared memory\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
}


void sharedsl_help_list()
{
    printf("sharedsl [modifiers] list\n");
    printf("\n  --lists skiplists in shared memory\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -v\t\t\tprints output with headers, counts and sizes\n");
}


void sharedsl_help_store(char *cmd, char *action)
{
    printf("sharedsl [modifiers] %s <name> <key> <value|file>\n", cmd);
    printf("\n  --%s\n", action);
    printf("\n  where:\n");
    printf("  <name>\t\tname of skiplist\n");
    printf("  <key>\t\t\tkey as a string\n");
    printf("  <value|file>\t\tvalue as a string, or the name of a file whose\n");
    printf("\t\t\tcontents are the value\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    if (strcmp(cmd, "put") == 0) {
        printf("  -v\t\t\tprints the value replaced, if any\n");
        printf("  -x\t\t\tprints the value replaced as a hex dump\n");
    }
}


void sharedsl_help_add()
{
    sharedsl_help_store("add", "adds a key and value, failing if the key exists");
}


void sharedsl_help_put()
{
    sharedsl_help_store("put", "adds a key and value, or replaces the value of the key");
}


void sharedsl_help_get()
{
    printf("sharedsl [modifiers] get <name> <key>\n");
    printf("\n  --prints the value of a key\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
    printf("  -v\t\t\tprints the token and length first\n");
}


void sharedsl_help_remove()
{
    printf("sharedsl [modifiers] remove <name> <key>\n");
    printf("\n  --removes a key and prints the value it had\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
    printf("  -v\t\t\tprints the token and length first\n");
}


void sharedsl_help_next()
{
    printf("sharedsl [modifiers] next <name> [<key>]\n");
    printf("\n  --prints the first key after key, or the first key, with its value,\n");
    printf("  as a line of dump\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -i\t\t\tprints key itself if it is present\n");
    printf("  -k\t\t\tprints the key only\n");
    printf("  -v\t\t\tprints token and length before the key\n");
    printf("  -x\t\t\tprints the value as a hex dump after the key\n");
}


void sharedsl_help_pop()
{
    printf("sharedsl [modifiers] pop <name> low|high\n");
    printf("\n  --removes the smallest or the largest key and prints it with its\n");
    printf("  value, as a line of dump\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -v\t\t\tprints token and length before the key\n");
    printf("  -x\t\t\tprints the value as a hex dump after the key\n");
}


void sharedsl_help_load()
{
    printf("sharedsl [modifiers] load <name> [<file>]\n");
    printf("\n  --puts a key and value for each line of a file, or of standard input\n");
    printf("\n  Each line is a key, then spaces or tabs, then the value, which runs\n");
    printf("  to the end of the line.\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -v\t\t\tprints the number of lines stored\n");
}


void sharedsl_help_dump()
{
    printf("sharedsl [modifiers] dump <name> [<from> [<to>]]\n");
    printf("\n  --prints the keys and values of a skiplist in key order, one per line:\n");
    printf("  the key, a tab, then the value, which is the format load reads.  With\n");
    printf("  from, keys before it are skipped, and with to, keys after it.  Keys\n");
    printf("  added or removed during the dump may or may not appear.\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -k\t\t\tprints keys only\n");
    printf("  -v\t\t\tprints token and length before each key\n");
    printf("  -x\t\t\tprints each value as a hex dump after its key\n");
}


void sharedsl_help(int argc, char *argv[], int index)
{
    printf("sharedsl [modifiers] <cmd>\n");
    printf("\n   cmds\t\t\t actions\n");
    printf("  ------\t\t----------\n");
    printf("  add\t\t\tadd key and value, fails if key exists\n");
    printf("  create\t\tcreate skiplist\n");
    printf("  destroy\t\tdestroy skiplist\n");
    printf("  dump\t\t\tprint keys and values in key order, or those in a range\n");
    printf("  get\t\t\tprint value of key\n");
    printf("  help\t\t\tprint list of commands\n");
    printf("  list\t\t\tlist of skiplists\n");
    printf("  load\t\t\tput a key and value for each line of input\n");
    printf("  next\t\t\tprint the first key after a key, and its value\n");
    printf("  pop\t\t\tremove and print the smallest or largest key\n");
    printf("  put\t\t\tadd key and value, or replace value of key\n");
    printf("  remove\t\tremove key and print its value\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
    printf("  -v\t\t\tprints output with headers\n");
}


long sharedsl_atol(
    char *array,
    int length
)   {
    long result = 0;
    int i = 0;

    while (i < length && array[i] == ' ') {
        i++;
    }
    if (i == length) {
        return -1;
    }
    for (; i < length && array[i] >= '0' && array[i] <= '9'; i++) {
        result *= 10;
        result += array[i] - '0';
    }
    if (i < length) {
        return -1;
    }
    return result;
}


bool contains_param(
    char *string,
    char c
)   {
    int i = strlen(string) - 1;
    for (; i >= 0; i--) {
        if (string[i] == c) {
            return true;
        }
    }
    return false;
}


modifiers_s parse_modifiers(
    int argc,
    char **argv,
    int index,
    char *pattern
)   {
    modifiers_s result = {0};
    int i;
    char *param;

    for (i = 1; i < index; i++) {
        param = argv[i];
        if (param[0] != '-') {
            printf("invalid modifier %s\n", argv[i]);
            exit(1);
        }
        if (!contains_param(PERMIT, param[1])) {
            printf("error: unrecognized modifier %s\n", argv[i]);
            exit(1);
        }
        if (!contains_param(pattern, param[1])) {
            printf("warning: invalid modifier %s will be ignored\n\n", argv[i]);
            continue;
        }
        switch (param[1]) {
        case 'h' :
            result.help = true;
            break;
        case 'i' :
            result.inclusive = true;
            break;
        case 'k' :
            result.keys = true;
            break;
        case 'v' :
            result.verbose = true;
            break;
        case 'x' :
            result.hex = true;
            break;
        default :
            printf("unrecognized modifier or parameter\n");
            exit(1);
        }
    }
    return result;
}


// opens a skiplist, printing the reason if it cannot be opened
shr_sl_s *open_sl(
    char *name
)   {
    shr_sl_s *sl = NULL;
    sh_status_e status = shr_sl_open(&sl, name);

    if (status == SH_OK) {
        return sl;
    }
    if (status == SH_ERR_ARG) {
        printf("sharedsl:  invalid argument for open function\n");
    } else if (status == SH_ERR_ACCESS) {
        printf("sharedsl:  permission error for skiplist name\n");
    } else if (status == SH_ERR_EXIST) {
        printf("sharedsl:  skiplist name does not exist\n");
    } else if (status == SH_ERR_PATH) {
        printf("sharedsl:  error in skiplist name path\n");
    } else if (status == SH_ERR_STATE) {
        printf("sharedsl:  not a skiplist, or a skiplist of another version\n");
    } else {
        printf("sharedsl:  system call error\n");
    }
    return NULL;
}


// prints what went wrong with a call on a key; returns true if it succeeded
bool report_status(
    sh_status_e status,
    char *function
)   {
    switch (status) {
    case SH_OK :
        return true;
    case SH_ERR_ARG :
        printf("sharedsl:  invalid argument for %s function\n", function);
        break;
    case SH_ERR_EMPTY :
        printf("sharedsl:  no key\n");
        break;
    case SH_ERR_NO_MATCH :
        printf("sharedsl:  key not found\n");
        break;
    case SH_ERR_CONFLICT :
        printf("sharedsl:  key exists\n");
        break;
    case SH_ERR_NOMEM :
        printf("sharedsl:  not enough memory to complete %s\n", function);
        break;
    case SH_ERR_LIMIT :
        printf("sharedsl:  skiplist is full, and the key would be evicted first\n");
        break;
    default :
        printf("sharedsl:  %s failed with status %d\n", function, (int)status);
        break;
    }
    return false;
}


void hex_format(
    uint8_t *data,
    long length
)   {
    int32_t output = 0;

    while (output < length) {

        // calculate number of bytes to output
        int32_t num_bytes = HEX_LINE_LEN;
        if (output + HEX_LINE_LEN > length) {
            num_bytes = length - output;
        }

        // print header if span interval is reached
        if (output % HEX_HDR_SPAN == 0) {
            printf("\n     0  1  2  3  4  5  6  7  8  9  A  B  C  D  E  F");
            printf("\n     -----------------------------------------------");
        }

        // print displacement column
        printf("\n%04X ", output);

        // print hex columns
        int32_t i;
        for (i = 0; i < num_bytes; ++i) {
           printf("%02X ", data[i + output] & 0xff);
        }

        // fill columns with spaces if not a complete line
        if (num_bytes != HEX_LINE_LEN) {
           for(i = 0; i < (HEX_LINE_LEN - num_bytes); ++i) {
               printf("   ");
           }
        }

        // print character columns
        printf("   ");
        for (i = 0; i < num_bytes; i++) {
            if (isprint(data[i + output])) {
                putchar(data[i + output]);
            } else {
                putchar('.');
            }
        }
       output += num_bytes;
    }
    putchar('\n');
}


// prints the value of an item
void print_value(
    sl_item_s *item,
    modifiers_s param
)   {
    if (item->value == NULL) {
        return;
    }

    if (param.verbose) {
        printf("token:  %ld\n", item->token);
        printf("length: %zu\n", item->vlength);
    }

    if (param.hex) {
        hex_format(item->value, item->vlength);
    } else {
        fwrite(item->value, 1, item->vlength, stdout);
        putchar('\n');
    }
}


// prints an item with its key as a line of dump
void print_entry(
    sl_item_s *item,
    modifiers_s param
)   {
    if (param.verbose) {
        printf("%ld\t%zu\t", item->token, item->vlength);
    }
    fwrite(item->key, 1, item->klength, stdout);
    if (param.keys || item->value == NULL) {
        putchar('\n');
    } else if (param.hex) {
        putchar('\n');
        hex_format(item->value, item->vlength);
    } else {
        putchar('\t');
        fwrite(item->value, 1, item->vlength, stdout);
        putchar('\n');
    }
}


void sharedsl_create(int argc, char *argv[], int index)
{
    int args = argc - index + 1;
    if (args < 3 || args > 5) {
        sharedsl_help_create();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "h");
    if (param.help) {
        sharedsl_help_create();
        return;
    }

    long max_size = 0;
    if (args >= 4) {
        max_size = sharedsl_atol(argv[index + 2], strlen(argv[index + 2]));
        if (max_size < 0 || (max_size & 4095) != 0) {
            printf("sharedsl:  maximum size must be a multiple of 4096\n");
            return;
        }
    }

    sl_full_e mode = SL_EVICT_LOW;
    if (args == 5) {
        char *m = argv[index + 3];
        if (strcmp(m, "low") == 0) {
            mode = SL_EVICT_LOW;
        } else if (strcmp(m, "high") == 0) {
            mode = SL_EVICT_HIGH;
        } else if (strcmp(m, "fail") == 0) {
            mode = SL_FAIL_WHEN_FULL;
        } else {
            sharedsl_help_create();
            return;
        }
    }

    shr_sl_s *sl = NULL;
    sh_status_e status = shr_sl_create(&sl, argv[index + 1], max_size, mode);
    if (status == SH_ERR_ARG) {
        printf("sharedsl:  invalid argument for create function\n");
    } else if (status == SH_ERR_ACCESS) {
        printf("sharedsl:  permission error for skiplist name\n");
    } else if (status == SH_ERR_EXIST) {
        printf("sharedsl:  skiplist name already exists\n");
    } else if (status == SH_ERR_PATH) {
        printf("sharedsl:  error in skiplist name path\n");
    } else if (status == SH_ERR_NOMEM) {
        printf("sharedsl:  not enough memory to create skiplist\n");
    } else if (status != SH_OK) {
        printf("sharedsl:  system call error\n");
    }

    if (sl != NULL) {
        shr_sl_close(&sl);
    }
}


void sharedsl_destroy(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 3) {
        sharedsl_help_destroy();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "h");
    if (param.help) {
        sharedsl_help_destroy();
        return;
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        return;
    }

    sh_status_e status = shr_sl_destroy(&sl);
    if (status == SH_ERR_ARG) {
        printf("sharedsl:  invalid argument for destroy function\n");
    } else if (status != SH_OK) {
        printf("sharedsl:  system call error\n");
    }
}


char *full_name(
    sl_full_e mode
)   {
    switch (mode) {
    case SL_EVICT_LOW :     return "evict low";
    case SL_EVICT_HIGH :    return "evict high";
    default :               return "fail";
    }
}


void sharedsl_list(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 2) {
        sharedsl_help_list();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hv");
    if (param.help) {
        sharedsl_help_list();
        return;
    }

    struct dirent *entry;
    DIR *dir;
    dir = opendir(SHR_OBJ_DIR);
    if (dir == NULL) {
        printf("sharedsl: path does not exist to shared memory directory\n");
        exit(1);
    }

    if (param.verbose) {
        printf("\n\t skiplists \t\t  count \t\t   size \t when full\n");
        printf("\t-----------\t\t---------\t\t----------\t-----------\n");
    }

    char path[PATH_MAX];
    int offset = strlen(SHR_OBJ_DIR);
    memcpy(&path[0], SHR_OBJ_DIR, offset);
    shr_sl_s *sl = NULL;
    struct stat st;

    while((entry = readdir(dir))) {
        if (entry->d_name[0] == '.') {      // left by a creator that was killed
            continue;
        }
        memcpy(&path[0] + offset, entry->d_name, strlen(entry->d_name) + 1);
        int rc = stat(path, &st);
        if (rc == 0 && S_ISREG(st.st_mode) && shr_sl_is_valid(entry->d_name)) {
            if (shr_sl_open(&sl, entry->d_name) == SH_OK) {
                if (param.verbose) {
                    printf("\t%-16s\t%9li\t\t %9li\t %s\n",
                        entry->d_name, shr_sl_count(sl), st.st_size,
                        full_name(shr_sl_when_full(sl)));
                } else {
                    printf("%s\n", entry->d_name);
                }
                shr_sl_close(&sl);
            }
        }
    }

    if (param.verbose) {
        putchar('\n');
    }
    closedir(dir);
}


// stores value under key and reports the outcome
sh_status_e store_value(
    shr_sl_s *sl,
    char *key,
    void *value,
    size_t length,
    bool replace,
    modifiers_s param
)   {
    if (length == 0) {
        printf("sharedsl:  value is empty\n");
        return SH_ERR_ARG;
    }

    if (!replace) {
        sh_status_e status = shr_sl_add(sl, (uint8_t*)key, strlen(key), value, length);
        report_status(status, "add");
        return status;
    }

    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item = shr_sl_put(sl, (uint8_t*)key, strlen(key), value, length, &buffer, &size);
    if (report_status(item.status, "put") && (param.verbose || param.hex)) {
        if (item.value == NULL) {
            printf("sharedsl:  key was added\n");
        } else {
            print_value(&item, param);
        }
    }

    free(buffer);
    return item.status;
}


// stores the contents of a file under key, or the name itself if it is not
// the name of a regular file
void store_argument(
    shr_sl_s *sl,
    char *key,
    char *arg,
    bool replace,
    modifiers_s param
)   {
    struct stat st;
    int fd = open(arg, O_RDONLY, FILE_MODE);

    if (fd < 0 || fstat(fd, &st) < 0 || !S_ISREG(st.st_mode)) {
        if (fd >= 0) {
            close(fd);
        }
        store_value(sl, key, arg, strlen(arg), replace, param);
        return;
    }

    if (st.st_size == 0) {
        printf("sharedsl:  file is empty\n");
        close(fd);
        return;
    }

    void *data = mmap(0, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    if (data == MAP_FAILED) {
        printf("sharedsl: unable to map file\n");
        close(fd);
        return;
    }

    store_value(sl, key, data, st.st_size, replace, param);
    munmap(data, st.st_size);
    close(fd);
}


void sharedsl_store(int argc, char *argv[], int index, bool replace)
{
    void (*help)() = replace ? sharedsl_help_put : sharedsl_help_add;

    if ((argc - index + 1) != 5) {
        (*help)();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, replace ? "hvx" : "h");
    if (param.help) {
        (*help)();
        return;
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        return;
    }

    store_argument(sl, argv[index + 2], argv[index + 3], replace, param);
    shr_sl_close(&sl);
}


void sharedsl_add(int argc, char *argv[], int index)
{
    sharedsl_store(argc, argv, index, false);
}


void sharedsl_put(int argc, char *argv[], int index)
{
    sharedsl_store(argc, argv, index, true);
}


void sharedsl_get(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 4) {
        sharedsl_help_get();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hvx");
    if (param.help) {
        sharedsl_help_get();
        return;
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    char *key = argv[index + 2];
    sl_item_s item = shr_sl_get(sl, (uint8_t*)key, strlen(key), &buffer, &size);
    if (report_status(item.status, "get")) {
        print_value(&item, param);
    }

    free(buffer);
    shr_sl_close(&sl);
}


void sharedsl_remove(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 4) {
        sharedsl_help_remove();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hvx");
    if (param.help) {
        sharedsl_help_remove();
        return;
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    char *key = argv[index + 2];
    sl_item_s item = shr_sl_remove(sl, (uint8_t*)key, strlen(key), &buffer, &size);
    if (report_status(item.status, "remove")) {
        print_value(&item, param);
    }

    free(buffer);
    shr_sl_close(&sl);
}


void sharedsl_next(int argc, char *argv[], int index)
{
    int args = argc - index + 1;
    if (args < 3 || args > 4) {
        sharedsl_help_next();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hikvx");
    if (param.help) {
        sharedsl_help_next();
        return;
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        return;
    }

    char *key = (args == 4) ? argv[index + 2] : NULL;
    int flags = (param.inclusive ? SL_INCLUSIVE : 0) | (param.keys ? SL_KEYS_ONLY : 0);
    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item = shr_sl_next(sl, (uint8_t*)key, key ? strlen(key) : 0, flags,
                                 &buffer, &size);
    if (report_status(item.status, "next")) {
        print_entry(&item, param);
    }

    free(buffer);
    shr_sl_close(&sl);
}


void sharedsl_pop(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 4) {
        sharedsl_help_pop();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hvx");
    if (param.help) {
        sharedsl_help_pop();
        return;
    }

    sl_end_e end;
    if (strcmp(argv[index + 2], "low") == 0) {
        end = SL_LOW;
    } else if (strcmp(argv[index + 2], "high") == 0) {
        end = SL_HIGH;
    } else {
        sharedsl_help_pop();
        return;
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    sl_item_s item = shr_sl_pop(sl, end, &buffer, &size);
    if (report_status(item.status, "pop")) {
        print_entry(&item, param);
    }

    free(buffer);
    shr_sl_close(&sl);
}


char *readline(
    FILE *input
)   {
    int size = BUFFSIZE;
    int len = 0;
    char *line = malloc(size);

    if (line == NULL) {
        return NULL;
    }

    int c;
    while ((c = fgetc(input)) != EOF && c != '\n') {
        if (len + 1 >= size) {
            size *= 2;
            char *bigger = realloc(line, size);
            if (bigger == NULL) {
                free(line);
                return NULL;
            }
            line = bigger;
        }
        line[len++] = c;
    }

    if (c == EOF && len == 0) {
        free(line);
        return NULL;
    }

    line[len] = '\0';
    return line;
}


void sharedsl_load(int argc, char *argv[], int index)
{
    if ((argc - index + 1) < 3 || (argc - index + 1) > 4) {
        sharedsl_help_load();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hv");
    if (param.help) {
        sharedsl_help_load();
        return;
    }

    FILE *input = stdin;
    if ((argc - index + 1) == 4) {
        input = fopen(argv[index + 2], "r");
        if (input == NULL) {
            printf("sharedsl: unable to open file\n");
            return;
        }
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        if (input != stdin) {
            fclose(input);
        }
        return;
    }

    long stored = 0;
    long skipped = 0;
    char *line;
    while ((line = readline(input)) != NULL) {
        // key, then spaces or tabs, then value to the end of the line
        char *key = line + strspn(line, " \t");
        char *end = key + strcspn(key, " \t");
        char *value = end + strspn(end, " \t");
        if (*key == '\0' || *value == '\0') {
            if (*key != '\0') {
                skipped++;
            }
            free(line);
            continue;
        }
        *end = '\0';
        if (store_value(sl, key, value, strlen(value), true, (modifiers_s){0}) == SH_OK) {
            stored++;
        } else {
            skipped++;
        }
        free(line);
    }

    if (param.verbose) {
        printf("stored:  %ld\n", stored);
        if (skipped) {
            printf("skipped: %ld\n", skipped);
        }
    }

    if (input != stdin) {
        fclose(input);
    }
    shr_sl_close(&sl);
}


// compares a key with a bound as the skiplist orders keys
int compare_key(
    void *key,
    size_t klength,
    char *bound
)   {
    size_t blength = strlen(bound);
    size_t n = klength < blength ? klength : blength;
    int diff = memcmp(key, bound, n);
    if (diff == 0) {
        diff = (klength > blength) - (klength < blength);
    }
    return diff;
}


void sharedsl_dump(int argc, char *argv[], int index)
{
    int args = argc - index + 1;
    if (args < 3 || args > 5) {
        sharedsl_help_dump();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hkvx");
    if (param.help) {
        sharedsl_help_dump();
        return;
    }

    shr_sl_s *sl = open_sl(argv[index + 1]);
    if (sl == NULL) {
        return;
    }

    char *from = (args >= 4) ? argv[index + 2] : NULL;
    char *to = (args == 5) ? argv[index + 3] : NULL;
    int flags = param.keys ? SL_KEYS_ONLY : 0;
    void *buffer = NULL;
    size_t size = 0;
    void *last = NULL;
    size_t llen = 0;
    long count = 0;

    sl_item_s item = shr_sl_next(sl, (uint8_t*)from, from ? strlen(from) : 0,
                                 flags | SL_INCLUSIVE, &buffer, &size);
    while (item.status == SH_OK) {
        if (to != NULL && compare_key(item.key, item.klength, to) > 0) {
            break;
        }
        count++;
        print_entry(&item, param);

        // the key is in the buffer the next call fills
        free(last);
        last = malloc(item.klength);
        if (last == NULL) {
            item.status = SH_ERR_NOMEM;
            break;
        }
        llen = item.klength;
        memcpy(last, item.key, llen);
        item = shr_sl_next(sl, last, llen, flags, &buffer, &size);
    }

    if (item.status != SH_OK && item.status != SH_ERR_EMPTY) {
        report_status(item.status, "dump");
    }

    if (param.verbose) {
        printf("entries: %ld\n", count);
    }

    free(last);
    free(buffer);
    shr_sl_close(&sl);
}


cmd_f cmds[] = {
    sharedsl_help,
    sharedsl_create,
    sharedsl_destroy,
    sharedsl_list,
    sharedsl_add,
    sharedsl_put,
    sharedsl_get,
    sharedsl_remove,
    sharedsl_next,
    sharedsl_pop,
    sharedsl_load,
    sharedsl_dump
};


int main(
    int argc,
    char *argv[]
)   {
    int index = 1;

    if (argc < 2) {
        sharedsl_help(argc, argv, index);
        return 0;
    }

    while (index < argc) {
        if (argv[index][0] != '-') {
            break;
        }
        index++;
    }

    if (argc == index) {
        sharedsl_help(argc, argv, index);
        return 0;
    }

    int length = strlen(argv[index]);
    int i;
    for (i = 0; i < CODE_MAX; i++) {
        if ((length == strlen(cmd_str[i])) && (memcmp(argv[index],
                cmd_str[i],
                length) == 0)) {
            (*cmds[i])(argc, argv, index);
            break;
        }
    }

    if (i == CODE_MAX) {
        sharedsl_help(argc, argv, index);
    }

    return 0;
}

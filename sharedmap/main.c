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

#include <shared_map.h>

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

#define PERMIT "fhkvx"
#define HEX_LINE_LEN 16
#define HEX_HDR_SPAN 256
#define SHR_OBJ_DIR "/dev/shm/"
#define FILE_MODE (S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
#define BUFFSIZE 256

typedef void (*cmd_f)(int argc, char *argv[], int index);

typedef struct modifiers {
    bool      fail;
    bool      help;
    bool      hex;
    bool      keys;
    bool      verbose;
} modifiers_s;

// how a value is stored: insert only, insert or replace, replace if unchanged
typedef enum store_mode {
    STORE_ADD,
    STORE_PUT,
    STORE_UPDATE
} store_mode_e;

char *cmd_str[] = {
    "help",
    "create",
    "destroy",
    "list",
    "add",
    "put",
    "get",
    "remove",
    "update",
    "delete",
    "attr",
    "select",
    "load",
    "dump",
    "watch"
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
    UPDATE,
    DELETE,
    ATTR,
    SELECT,
    LOAD,
    DUMP,
    WATCH,
    CODE_MAX
} cmd_code_e;


void sharedmap_help_create()
{
    printf("sharedmap [-f] create <name> [<maxsize>]\n");
    printf("\n  --creates a named map in shared memory\n");
    printf("\n  where:\n");
    printf("  <name>\t\tname of map\n");
    printf("  <maxsize>\t\toptional memory limit in bytes, at which the map\n");
    printf("\t\t\tevicts the entries written longest ago; defaults to no limit\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -f\t\t\tat the limit, refuse adds and puts instead of evicting\n");
    printf("  -h\t\t\tprints help for the specified command\n");
}


void sharedmap_help_destroy()
{
    printf("sharedmap destroy <name>\n");
    printf("\n  --destroys a named map in shared memory\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
}


void sharedmap_help_list()
{
    printf("sharedmap [modifiers] list\n");
    printf("\n  --lists maps in shared memory\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -v\t\t\tprints output with headers, counts and sizes\n");
}


void sharedmap_help_store(char *cmd, char *action, bool token)
{
    printf("sharedmap [modifiers] %s <name> <key> <value|file>%s\n", cmd,
        token ? " <token>" : "");
    printf("\n  --%s\n", action);
    printf("\n  where:\n");
    printf("  <name>\t\tname of map\n");
    printf("  <key>\t\t\tkey as a string\n");
    printf("  <value|file>\t\tvalue as a string, or the name of a file whose\n");
    printf("\t\t\tcontents are the value\n");
    if (token) {
        printf("  <token>\t\tstate token printed by an earlier command with -v\n");
    }
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -v\t\t\tprints the state token of the stored value\n");
}


void sharedmap_help_add()
{
    sharedmap_help_store("add", "adds a key and value, failing if the key exists", false);
}


void sharedmap_help_put()
{
    sharedmap_help_store("put", "adds a key and value, or replaces the value of the key",
        false);
}


void sharedmap_help_update()
{
    sharedmap_help_store("update",
        "replaces the value of a key if it has not changed since the token was read", true);
}


void sharedmap_help_get()
{
    printf("sharedmap [modifiers] get <name> <key>\n");
    printf("\n  --prints the value of a key\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
    printf("  -v\t\t\tprints the state token, type and length first\n");
}


void sharedmap_help_remove()
{
    printf("sharedmap [modifiers] remove <name> <key>\n");
    printf("\n  --removes a key and prints the value it had\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
    printf("  -v\t\t\tprints the state token, type and length first\n");
}


void sharedmap_help_delete()
{
    printf("sharedmap [modifiers] delete <name> <key> <token>\n");
    printf("\n  --removes a key if its value has not changed since the token was read\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
    printf("  -v\t\t\tprints the state token, type and length first\n");
}


void sharedmap_help_attr()
{
    printf("sharedmap attr <name> <key>\n");
    printf("\n  --prints the type and length of each field of a value without reading it\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
}


void sharedmap_help_select()
{
    printf("sharedmap [modifiers] select <name> <key> <field> <offset> <length>\n");
    printf("\n  --prints part of one field of a value\n");
    printf("\n  where:\n");
    printf("  <field>\t\tnumber of the field, starting at 0\n");
    printf("  <offset>\t\tfirst byte of the field to print\n");
    printf("  <length>\t\tmost bytes to print\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
}


void sharedmap_help_load()
{
    printf("sharedmap [modifiers] load <name> [<file>]\n");
    printf("\n  --puts a key and value for each line of a file, or of standard input\n");
    printf("\n  Each line is a key, then spaces or tabs, then the value, which runs\n");
    printf("  to the end of the line.\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -v\t\t\tprints the number of lines stored\n");
}


void sharedmap_help_dump()
{
    printf("sharedmap [modifiers] dump <name> [<prefix>]\n");
    printf("\n  --prints every key and value of a map, or those whose key begins\n");
    printf("  with prefix, one per line: the key, a tab, then the value, which is\n");
    printf("  the format load reads.  The fields of a vector value are separated\n");
    printf("  by tabs.  Keys come in no useful order.  A map that changes during\n");
    printf("  the dump may have a key printed twice, and keys added or removed\n");
    printf("  meanwhile may or may not appear.\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -k\t\t\tprints keys only\n");
    printf("  -v\t\t\tprints token, type and length before each key\n");
    printf("  -x\t\t\tprints each value as a hex dump after its key\n");
}


void sharedmap_help(int argc, char *argv[], int index)
{
    printf("sharedmap [modifiers] <cmd>\n");
    printf("\n   cmds\t\t\t actions\n");
    printf("  ------\t\t----------\n");
    printf("  add\t\t\tadd key and value, fails if key exists\n");
    printf("  attr\t\t\tprint types and lengths of the fields of a value\n");
    printf("  create\t\tcreate map\n");
    printf("  delete\t\tremove key if value is unchanged since token\n");
    printf("  destroy\t\tdestroy map\n");
    printf("  dump\t\t\tprint every key and value, or those under a key prefix\n");
    printf("  get\t\t\tprint value of key\n");
    printf("  help\t\t\tprint list of commands\n");
    printf("  list\t\t\tlist of maps\n");
    printf("  load\t\t\tput a key and value for each line of input\n");
    printf("  put\t\t\tadd key and value, or replace value of key\n");
    printf("  remove\t\tremove key and print its value\n");
    printf("  select\t\tprint part of one field of a value\n");
    printf("  update\t\treplace value if unchanged since token\n");
    printf("  watch\t\t\tprint keys and values as they change\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -x\t\t\tprints output as hex dump\n");
    printf("  -v\t\t\tprints output with headers\n");
}


long sharedmap_atol(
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
        case 'f' :
            result.fail = true;
            break;
        case 'h' :
            result.help = true;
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


// opens a map, printing the reason if it cannot be opened
shr_map_s *open_map(
    char *name
)   {
    shr_map_s *map = NULL;
    sh_status_e status = shr_map_open(&map, name);

    if (status == SH_OK) {
        return map;
    }
    if (status == SH_ERR_ARG) {
        printf("sharedmap:  invalid argument for open function\n");
    } else if (status == SH_ERR_ACCESS) {
        printf("sharedmap:  permission error for map name\n");
    } else if (status == SH_ERR_EXIST) {
        printf("sharedmap:  map name does not exist\n");
    } else if (status == SH_ERR_PATH) {
        printf("sharedmap:  error in map name path\n");
    } else if (status == SH_ERR_STATE) {
        printf("sharedmap:  not a map, or a map of another version\n");
    } else {
        printf("sharedmap:  system call error\n");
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
        printf("sharedmap:  invalid argument for %s function\n", function);
        break;
    case SH_ERR_EMPTY :
        printf("sharedmap:  map is empty\n");
        break;
    case SH_ERR_NO_MATCH :
        printf("sharedmap:  key not found\n");
        break;
    case SH_ERR_CONFLICT :
        printf("sharedmap:  key exists or token does not match, current value follows\n");
        break;
    case SH_ERR_NOMEM :
        printf("sharedmap:  not enough memory to complete %s\n", function);
        break;
    case SH_ERR_BOUNDS :
        printf("sharedmap:  no such field\n");
        break;
    default :
        printf("sharedmap:  %s failed with status %d\n", function, (int)status);
        break;
    }
    return false;
}


char *type_name(
    sh_type_e type
)   {
    switch (type) {
    case SH_TUPLE_T :   return "tuple";
    case SH_OBJ_T :     return "object";
    case SH_INTEGER_T : return "integer";
    case SH_FLOAT_T :   return "float";
    case SH_ASCII_T :   return "ascii";
    case SH_UTF8_T :    return "utf-8";
    case SH_DICT_T :    return "dict";
    case SH_JSON_T :    return "json";
    case SH_XML_T :     return "xml";
    default :           return "other";
    }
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


// prints the value an item holds, one field after another
void print_item(
    sm_item_s *item,
    modifiers_s param
)   {
    if (item->value == NULL) {
        return;
    }

    if (param.verbose) {
        printf("token:  %ld\n", item->token);
        printf("type:   %s\n", type_name(item->type));
        printf("length: %zu\n", item->vlength);
        if (item->vcount > 1) {
            printf("fields: %d\n", item->vcount);
        }
    }

    if (item->vcount > 1 && item->vector != NULL) {
        for (int i = 0; i < item->vcount; i++) {
            if (param.verbose) {
                printf("field %d: %s, %zu bytes\n", i,
                    type_name(item->vector[i].type), item->vector[i].len);
            }
            if (param.hex) {
                hex_format(item->vector[i].base, item->vector[i].len);
            } else {
                fwrite(item->vector[i].base, 1, item->vector[i].len, stdout);
                putchar('\n');
            }
        }
        return;
    }

    if (param.hex) {
        hex_format(item->value, item->vlength);
    } else {
        fwrite(item->value, 1, item->vlength, stdout);
        putchar('\n');
    }
}


void sharedmap_create(int argc, char *argv[], int index)
{
    if ((argc - index + 1) < 3 || (argc - index + 1) > 4) {
        sharedmap_help_create();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "fh");
    if (param.help) {
        sharedmap_help_create();
        return;
    }

    long max_size = 0;
    if ((argc - index + 1) == 4) {
        max_size = sharedmap_atol(argv[index + 2], strlen(argv[index + 2]));
        if (max_size < 0) {
            printf("sharedmap:  invalid maximum size\n");
            return;
        }
    }

    shr_map_s *map = NULL;
    sh_status_e status = shr_map_create_mode(&map, argv[index + 1], max_size,
                             param.fail ? SM_FAIL_WHEN_FULL : SM_EVICT_WHEN_FULL);
    if (status == SH_ERR_ARG) {
        printf("sharedmap:  invalid argument for create function\n");
    } else if (status == SH_ERR_ACCESS) {
        printf("sharedmap:  permission error for map name\n");
    } else if (status == SH_ERR_EXIST) {
        printf("sharedmap:  map name already exists\n");
    } else if (status == SH_ERR_PATH) {
        printf("sharedmap:  error in map name path\n");
    } else if (status == SH_ERR_NOMEM) {
        printf("sharedmap:  not enough memory to create map\n");
    } else if (status != SH_OK) {
        printf("sharedmap:  system call error\n");
    }

    if (map != NULL) {
        shr_map_close(&map);
    }
}


void sharedmap_destroy(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 3) {
        sharedmap_help_destroy();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "h");
    if (param.help) {
        sharedmap_help_destroy();
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    sh_status_e status = shr_map_destroy(&map);
    if (status == SH_ERR_ARG) {
        printf("sharedmap:  invalid argument for destroy function\n");
    } else if (status != SH_OK) {
        printf("sharedmap:  system call error\n");
    }
}


void sharedmap_list(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 2) {
        sharedmap_help_list();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hv");
    if (param.help) {
        sharedmap_help_list();
        return;
    }

    struct dirent *entry;
    DIR *dir;
    dir = opendir(SHR_OBJ_DIR);
    if (dir == NULL) {
        printf("sharedmap: path does not exist to shared memory directory\n");
        exit(1);
    }

    if (param.verbose) {
        printf("\n\t  maps  \t\t  count \t\t   size \t when full\n");
        printf("\t--------\t\t---------\t\t----------\t-----------\n");
    }

    char path[PATH_MAX];
    int offset = strlen(SHR_OBJ_DIR);
    memcpy(&path[0], SHR_OBJ_DIR, offset);
    shr_map_s *map = NULL;
    struct stat st;

    while((entry = readdir(dir))) {
        if (entry->d_name[0] == '.') {      // left by a creator that was killed
            continue;
        }
        memcpy(&path[0] + offset, entry->d_name, strlen(entry->d_name) + 1);
        int rc = stat(path, &st);
        if (rc == 0 && S_ISREG(st.st_mode)) {
            if (shr_map_open(&map, entry->d_name) == SH_OK) {
                if (param.verbose) {
                    printf("\t%-16s\t%9li\t\t %9li\t %s\n",
                        entry->d_name, shr_map_count(map), st.st_size,
                        shr_map_when_full(map) == SM_FAIL_WHEN_FULL ? "fail" : "evict");
                } else {
                    printf("%s\n", entry->d_name);
                }
                shr_map_close(&map);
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
    shr_map_s *map,
    char *key,
    void *value,
    size_t length,
    store_mode_e mode,
    long token,
    modifiers_s param,
    bool quiet
)   {
    void *buffer = NULL;
    size_t size = 0;
    sm_item_s item;
    char *function;

    if (length == 0) {
        printf("sharedmap:  value is empty\n");
        return SH_ERR_ARG;
    }

    if (mode == STORE_ADD) {
        function = "add";
        item = shr_map_add(map, (uint8_t*)key, strlen(key), value, length, &buffer, &size);
    } else if (mode == STORE_PUT) {
        function = "put";
        item = shr_map_put(map, (uint8_t*)key, strlen(key), value, length, &buffer, &size);
    } else {
        function = "update";
        item = shr_map_update(map, (uint8_t*)key, strlen(key), value, length, &buffer,
            &size, token);
    }

    if (report_status(item.status, function)) {
        if (param.verbose && !quiet) {
            printf("token:  %ld\n", item.token);
        }
    } else if (item.status == SH_ERR_CONFLICT) {
        print_item(&item, (modifiers_s){ .verbose = true });
    }

    free(buffer);
    return item.status;
}


// stores the contents of a file under key, or the name itself if it is not
// the name of a regular file
void store_argument(
    shr_map_s *map,
    char *key,
    char *arg,
    store_mode_e mode,
    long token,
    modifiers_s param
)   {
    struct stat st;
    int fd = open(arg, O_RDONLY, FILE_MODE);

    if (fd < 0 || fstat(fd, &st) < 0 || !S_ISREG(st.st_mode)) {
        if (fd >= 0) {
            close(fd);
        }
        store_value(map, key, arg, strlen(arg), mode, token, param, false);
        return;
    }

    if (st.st_size == 0) {
        printf("sharedmap:  file is empty\n");
        close(fd);
        return;
    }

    void *data = mmap(0, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    if (data == MAP_FAILED) {
        printf("sharedmap: unable to map file\n");
        close(fd);
        return;
    }

    store_value(map, key, data, st.st_size, mode, token, param, false);
    munmap(data, st.st_size);
    close(fd);
}


void sharedmap_store(int argc, char *argv[], int index, store_mode_e mode)
{
    void (*help)() = (mode == STORE_ADD) ? sharedmap_help_add :
                     (mode == STORE_PUT) ? sharedmap_help_put : sharedmap_help_update;
    int expected = (mode == STORE_UPDATE) ? 6 : 5;

    if ((argc - index + 1) != expected) {
        (*help)();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hv");
    if (param.help) {
        (*help)();
        return;
    }

    long token = 0;
    if (mode == STORE_UPDATE) {
        token = sharedmap_atol(argv[index + 4], strlen(argv[index + 4]));
        if (token < 0) {
            printf("sharedmap:  invalid token\n");
            return;
        }
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    store_argument(map, argv[index + 2], argv[index + 3], mode, token, param);
    shr_map_close(&map);
}


void sharedmap_add(int argc, char *argv[], int index)
{
    sharedmap_store(argc, argv, index, STORE_ADD);
}


void sharedmap_put(int argc, char *argv[], int index)
{
    sharedmap_store(argc, argv, index, STORE_PUT);
}


void sharedmap_update(int argc, char *argv[], int index)
{
    sharedmap_store(argc, argv, index, STORE_UPDATE);
}


void sharedmap_get(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 4) {
        sharedmap_help_get();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hvx");
    if (param.help) {
        sharedmap_help_get();
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    char *key = argv[index + 2];
    sm_item_s item = shr_map_get(map, (uint8_t*)key, strlen(key), &buffer, &size);
    if (report_status(item.status, "get")) {
        print_item(&item, param);
    }

    free(buffer);
    shr_map_close(&map);
}


void sharedmap_remove(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 4) {
        sharedmap_help_remove();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hvx");
    if (param.help) {
        sharedmap_help_remove();
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    char *key = argv[index + 2];
    sm_item_s item = shr_map_remove(map, (uint8_t*)key, strlen(key), &buffer, &size);
    if (report_status(item.status, "remove")) {
        print_item(&item, param);
    }

    free(buffer);
    shr_map_close(&map);
}


void sharedmap_delete(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 5) {
        sharedmap_help_delete();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hvx");
    if (param.help) {
        sharedmap_help_delete();
        return;
    }

    long token = sharedmap_atol(argv[index + 3], strlen(argv[index + 3]));
    if (token < 1) {
        printf("sharedmap:  invalid token\n");
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    char *key = argv[index + 2];
    sm_item_s item = shr_map_delete(map, (uint8_t*)key, strlen(key), &buffer, &size, token);
    if (report_status(item.status, "delete")) {
        print_item(&item, param);
    } else if (item.status == SH_ERR_CONFLICT) {
        print_item(&item, (modifiers_s){ .verbose = true, .hex = param.hex });
    }

    free(buffer);
    shr_map_close(&map);
}


void sharedmap_attr(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 4) {
        sharedmap_help_attr();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "h");
    if (param.help) {
        sharedmap_help_attr();
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    char *key = argv[index + 2];
    sm_item_s item = shr_map_get_attr(map, (uint8_t*)key, strlen(key), &buffer, &size);
    if (report_status(item.status, "attr")) {
        printf("token:  %ld\n", item.token);
        printf("type:   %s\n", type_name(item.type));
        printf("length: %zu\n", item.vlength);
        printf("\n\t field \t\t  type  \t\t  length \n");
        printf("\t-------\t\t--------\t\t----------\n");
        for (int i = 0; i < item.vcount; i++) {
            printf("\t%7d\t\t%-8s\t\t%10zu\n", i,
                type_name(item.vector[i].type), item.vector[i].len);
        }
        putchar('\n');
    }

    free(buffer);
    shr_map_close(&map);
}


void sharedmap_select(int argc, char *argv[], int index)
{
    if ((argc - index + 1) != 7) {
        sharedmap_help_select();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hx");
    if (param.help) {
        sharedmap_help_select();
        return;
    }

    long field = sharedmap_atol(argv[index + 3], strlen(argv[index + 3]));
    long offset = sharedmap_atol(argv[index + 4], strlen(argv[index + 4]));
    long length = sharedmap_atol(argv[index + 5], strlen(argv[index + 5]));
    if (field < 0 || offset < 0 || length < 1) {
        printf("sharedmap:  invalid field, offset or length\n");
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    void *buffer = NULL;
    size_t size = 0;
    char *key = argv[index + 2];
    sm_item_s item = shr_map_get_select(map, (uint8_t*)key, strlen(key), field, offset,
        length, &buffer, &size);
    if (report_status(item.status, "select")) {
        if (item.vlength == 0) {
            printf("sharedmap:  offset is past the end of the field\n");
        } else if (param.hex) {
            hex_format(item.value, item.vlength);
        } else {
            fwrite(item.value, 1, item.vlength, stdout);
            putchar('\n');
        }
    }

    free(buffer);
    shr_map_close(&map);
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


void sharedmap_load(int argc, char *argv[], int index)
{
    if ((argc - index + 1) < 3 || (argc - index + 1) > 4) {
        sharedmap_help_load();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hv");
    if (param.help) {
        sharedmap_help_load();
        return;
    }

    FILE *input = stdin;
    if ((argc - index + 1) == 4) {
        input = fopen(argv[index + 2], "r");
        if (input == NULL) {
            printf("sharedmap: unable to open file\n");
            return;
        }
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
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
        if (store_value(map, key, value, strlen(value), STORE_PUT, 0, param, true) == SH_OK) {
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
    shr_map_close(&map);
}


void sharedmap_dump(int argc, char *argv[], int index)
{
    if ((argc - index + 1) < 3 || (argc - index + 1) > 4) {
        sharedmap_help_dump();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hkvx");
    if (param.help) {
        sharedmap_help_dump();
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    char *prefix = ((argc - index + 1) == 4) ? argv[index + 2] : NULL;
    size_t plen = prefix ? strlen(prefix) : 0;
    void *buffer = NULL;
    size_t size = 0;
    uint64_t cursor = 0;
    long count = 0;

    while (true) {
        sm_item_s item = shr_map_scan(map, &cursor, (uint8_t*)prefix, plen, 0,
                                      param.keys ? SM_SCAN_KEYS_ONLY : 0, &buffer, &size);
        if (item.status == SH_ERR_EMPTY) {
            break;
        }
        if (!report_status(item.status, "dump")) {
            break;
        }
        count++;
        if (param.verbose) {
            printf("%ld\t%s\t%zu\t", item.token, type_name(item.type), item.vlength);
        }
        fwrite(item.key, 1, item.klength, stdout);
        if (param.keys) {
            putchar('\n');
        } else if (param.hex) {
            putchar('\n');
            hex_format(item.value, item.vlength);
        } else if (item.vcount > 1 && item.vector != NULL) {
            for (int i = 0; i < item.vcount; i++) {
                putchar('\t');
                fwrite(item.vector[i].base, 1, item.vector[i].len, stdout);
            }
            putchar('\n');
        } else {
            putchar('\t');
            fwrite(item.value, 1, item.vlength, stdout);
            putchar('\n');
        }
    }

    if (param.verbose) {
        printf("entries: %ld\n", count);
    }

    free(buffer);
    shr_map_close(&map);
}


void sharedmap_help_watch()
{
    printf("sharedmap [modifiers] watch <name> [<prefix>]\n");
    printf("\n  --prints every key and value of a map, or those whose key begins with\n");
    printf("  prefix, then each key that is added or replaced, with its new value,\n");
    printf("  until interrupted.  Output is in the format of dump.  Removed keys are\n");
    printf("  not printed, and a key may be printed again with a value already shown.\n");
    printf("\n   modifiers\t\t effects\n");
    printf("  -----------\t\t---------\n");
    printf("  -h\t\t\tprints help for the specified command\n");
    printf("  -k\t\t\tprints keys only\n");
    printf("  -v\t\t\tprints token, type and length before each key\n");
}


void sharedmap_watch(int argc, char *argv[], int index)
{
    if ((argc - index + 1) < 3 || (argc - index + 1) > 4) {
        sharedmap_help_watch();
        return;
    }

    modifiers_s param = parse_modifiers(argc, argv, index, "hkv");
    if (param.help) {
        sharedmap_help_watch();
        return;
    }

    shr_map_s *map = open_map(argv[index + 1]);
    if (map == NULL) {
        return;
    }

    char *prefix = ((argc - index + 1) == 4) ? argv[index + 2] : NULL;
    size_t plen = prefix ? strlen(prefix) : 0;
    void *buffer = NULL;
    size_t size = 0;
    long after = 0;

    while (true) {
        long seen = shr_map_changes(map);
        long mark = shr_map_mark(map);
        uint64_t cursor = 0;
        while (true) {
            sm_item_s item = shr_map_scan(map, &cursor, (uint8_t*)prefix, plen, after,
                                          param.keys ? SM_SCAN_KEYS_ONLY : 0, &buffer, &size);
            if (item.status == SH_ERR_EMPTY) {
                break;
            }
            if (!report_status(item.status, "watch")) {
                free(buffer);
                shr_map_close(&map);
                return;
            }
            if (param.verbose) {
                printf("%ld\t%s\t%zu\t", item.token, type_name(item.type), item.vlength);
            }
            fwrite(item.key, 1, item.klength, stdout);
            if (!param.keys) {
                for (int i = 0; i < item.vcount && item.vector != NULL; i++) {
                    putchar('\t');
                    fwrite(item.vector[i].base, 1, item.vector[i].len, stdout);
                }
            }
            putchar('\n');
        }
        fflush(stdout);
        after = mark;
        if (shr_map_wait(map, seen, NULL) == SH_ERR_SYS) {
            printf("sharedmap:  wait failed\n");
            break;
        }
    }

    free(buffer);
    shr_map_close(&map);
}


cmd_f cmds[] = {
    sharedmap_help,
    sharedmap_create,
    sharedmap_destroy,
    sharedmap_list,
    sharedmap_add,
    sharedmap_put,
    sharedmap_get,
    sharedmap_remove,
    sharedmap_update,
    sharedmap_delete,
    sharedmap_attr,
    sharedmap_select,
    sharedmap_load,
    sharedmap_dump,
    sharedmap_watch
};


int main(
    int argc,
    char *argv[]
)   {
    int index = 1;

    if (argc < 2) {
        sharedmap_help(argc, argv, index);
        return 0;
    }

    while (index < argc) {
        if (argv[index][0] != '-') {
            break;
        }
        index++;
    }

    if (argc == index) {
        sharedmap_help(argc, argv, index);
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
        sharedmap_help(argc, argv, index);
    }

    return 0;
}

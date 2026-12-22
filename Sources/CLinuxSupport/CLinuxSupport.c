#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "CLinuxSupport.h"

#include <fcntl.h>
#include <stdio.h>

int tokenboard_rename_exclusively(int directory, const char *old_name, const char *new_name) {
    return renameat2(directory, old_name, directory, new_name, RENAME_NOREPLACE);
}

int tokenboard_open_path_flag(void) {
    return O_PATH;
}

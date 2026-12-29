#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "CLinuxSupport.h"

#include <fcntl.h>
#include <stdio.h>
#include <sys/socket.h>

int tokenboard_rename_exclusively(int directory, const char *old_name, const char *new_name) {
    return renameat2(directory, old_name, directory, new_name, RENAME_NOREPLACE);
}

int tokenboard_open_path_flag(void) {
    return O_PATH;
}

int tokenboard_peer_user_id(int descriptor, unsigned int *user_id) {
    struct ucred credentials;
    socklen_t size = sizeof credentials;
    if (getsockopt(descriptor, SOL_SOCKET, SO_PEERCRED, &credentials, &size) != 0) {
        return -1;
    }
    *user_id = credentials.uid;
    return 0;
}

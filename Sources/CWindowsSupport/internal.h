#ifndef TOKENBOARD_INTERNAL_H
#define TOKENBOARD_INTERNAL_H

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <errno.h>
#include <stdlib.h>

#include "CWindowsSupport.h"

/// Sets `errno` to the POSIX reason nearest to a Windows error and returns -1.
int tokenboard_fail(DWORD error);
/// The handle behind a descriptor, or INVALID_HANDLE_VALUE with `errno` set.
HANDLE tokenboard_handle(int descriptor);
/// Opens a path of any length, directories included; INVALID_HANDLE_VALUE with `errno` set when it fails.
HANDLE tokenboard_open_path(const wchar_t *path, DWORD access, DWORD flags);
/// Opens the same file or directory again, with other access; INVALID_HANDLE_VALUE with `errno` set when it fails.
HANDLE tokenboard_reopen(HANDLE handle, DWORD access, BOOL overlapped);
/// Whether the user running this program also runs `process`.
BOOL tokenboard_is_same_user(HANDLE process);
/// The access list of everything Tokenboard creates: the user, the system and administrators. Valid forever; NULL
/// with `errno` set when it cannot be made.
PSECURITY_DESCRIPTOR tokenboard_private_descriptor(BOOL for_directory);

#endif

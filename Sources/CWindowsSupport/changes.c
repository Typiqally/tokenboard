#include "internal.h"

#include <process.h>

/// The most a network drive accepts.
#define BUFFER_SIZE (64 * 1024)

struct folder {
    /// First, so that a finished read leads back here.
    OVERLAPPED overlapped;
    HANDLE handle;
    int number;
    int subtree;
    int removed;
    struct folder *next;
    DWORD buffer[BUFFER_SIZE / sizeof(DWORD)];
};

struct tokenboard_watcher {
    HANDLE port;
    /// Guards the list and `stopping`.
    SRWLOCK lock;
    struct folder *folders;
    int next_number;
    int stopping;
    tokenboard_change_handler handle;
    void (*release)(void *);
    void *context;
};

static BOOL read_changes(struct folder *folder) {
    ZeroMemory(&folder->overlapped, sizeof folder->overlapped);
    // The extended form says whether an entry is a directory without asking again, when it may be gone.
    DWORD names = FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME;
    DWORD content = FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_CREATION;
    return ReadDirectoryChangesExW(
        folder->handle, folder->buffer, BUFFER_SIZE, folder->subtree, folder->subtree ? names | content : names,
        NULL, &folder->overlapped, NULL, ReadDirectoryNotifyExtendedInformation
    );
}

static void report(tokenboard_watcher *watcher, struct folder *folder) {
    BYTE *position = (BYTE *)folder->buffer;
    while (1) {
        FILE_NOTIFY_EXTENDED_INFORMATION *entry = (FILE_NOTIFY_EXTENDED_INFORMATION *)position;
        enum tokenboard_change change;
        switch (entry->Action) {
        case FILE_ACTION_ADDED:
        case FILE_ACTION_RENAMED_NEW_NAME:
            change = tokenboard_change_appeared;
            break;
        case FILE_ACTION_REMOVED:
        case FILE_ACTION_RENAMED_OLD_NAME:
            change = tokenboard_change_vanished;
            break;
        default:
            change = tokenboard_change_modified;
        }
        int is_directory = (entry->FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
        if (change != tokenboard_change_modified || !is_directory) {
            watcher->handle(
                watcher->context, folder->number, change, is_directory, entry->FileName,
                entry->FileNameLength / sizeof(wchar_t)
            );
        }
        if (!entry->NextEntryOffset) return;
        position += entry->NextEntryOffset;
    }
}

/// Takes the folder off the list and returns whether the list is empty.
static BOOL forget(tokenboard_watcher *watcher, struct folder *folder) {
    AcquireSRWLockExclusive(&watcher->lock);
    struct folder **link = &watcher->folders;
    while (*link != folder) link = &(*link)->next;
    *link = folder->next;
    BOOL is_empty = !watcher->folders;
    ReleaseSRWLockExclusive(&watcher->lock);
    CloseHandle(folder->handle);
    free(folder);
    return is_empty;
}

static void free_watcher(tokenboard_watcher *watcher) {
    CloseHandle(watcher->port);
    if (watcher->release) watcher->release(watcher->context);
    free(watcher);
}

static unsigned __stdcall run(void *parameter) {
    tokenboard_watcher *watcher = parameter;
    BOOL is_stopping = FALSE;
    while (1) {
        DWORD size = 0;
        ULONG_PTR key = 0;
        OVERLAPPED *overlapped = NULL;
        BOOL succeeded = GetQueuedCompletionStatus(watcher->port, &size, &key, &overlapped, INFINITE);
        if (!overlapped) {
            // Only `tokenboard_watcher_stop` posts this. What the reads still under way write to must outlive them.
            is_stopping = TRUE;
            AcquireSRWLockShared(&watcher->lock);
            BOOL is_empty = !watcher->folders;
            for (struct folder *folder = watcher->folders; folder; folder = folder->next) {
                CancelIoEx(folder->handle, NULL);
            }
            ReleaseSRWLockShared(&watcher->lock);
            if (is_empty) break;
            continue;
        }
        struct folder *folder = (struct folder *)overlapped;
        AcquireSRWLockShared(&watcher->lock);
        BOOL is_removed = folder->removed;
        ReleaseSRWLockShared(&watcher->lock);
        if (!is_stopping && !is_removed && succeeded) {
            if (size) {
                report(watcher, folder);
            } else {
                watcher->handle(watcher->context, folder->number, tokenboard_change_overflow, 0, NULL, 0);
            }
            watcher->handle(watcher->context, folder->number, tokenboard_change_pause, 0, NULL, 0);
            if (read_changes(folder)) {
                // Removed or stopped since: the cancellation came too early for this read.
                AcquireSRWLockShared(&watcher->lock);
                if (folder->removed) CancelIoEx(folder->handle, NULL);
                ReleaseSRWLockShared(&watcher->lock);
                continue;
            }
        }
        if (!is_stopping && !is_removed) {
            watcher->handle(watcher->context, folder->number, tokenboard_change_ended, 0, NULL, 0);
            watcher->handle(watcher->context, folder->number, tokenboard_change_pause, 0, NULL, 0);
        }
        if (forget(watcher, folder) && is_stopping) break;
    }
    free_watcher(watcher);
    return 0;
}

tokenboard_watcher *tokenboard_watcher_create(
    tokenboard_change_handler handle, void (*release)(void *context), void *context
) {
    tokenboard_watcher *watcher = calloc(1, sizeof *watcher);
    if (!watcher) {
        _set_errno(ENOMEM);
        return NULL;
    }
    InitializeSRWLock(&watcher->lock);
    watcher->port = CreateIoCompletionPort(INVALID_HANDLE_VALUE, NULL, 0, 1);
    if (!watcher->port) {
        tokenboard_fail(GetLastError());
        free(watcher);
        return NULL;
    }
    watcher->handle = handle;
    watcher->context = context;
    uintptr_t thread = _beginthreadex(NULL, 256 * 1024, run, watcher, STACK_SIZE_PARAM_IS_A_RESERVATION, NULL);
    if (!thread) {
        CloseHandle(watcher->port);
        free(watcher);
        return NULL;
    }
    // Only now, so that a failed start leaves the context with the caller.
    watcher->release = release;
    CloseHandle((HANDLE)thread);
    return watcher;
}

static int add(tokenboard_watcher *watcher, HANDLE handle, int subtree) {
    struct folder *folder = calloc(1, sizeof *folder);
    if (!folder) {
        CloseHandle(handle);
        _set_errno(ENOMEM);
        return -1;
    }
    folder->handle = handle;
    folder->subtree = subtree;
    if (!CreateIoCompletionPort(handle, watcher->port, 1, 0)) {
        int result = tokenboard_fail(GetLastError());
        CloseHandle(handle);
        free(folder);
        return result;
    }
    AcquireSRWLockExclusive(&watcher->lock);
    int number = folder->number = ++watcher->next_number;
    folder->next = watcher->folders;
    watcher->folders = folder;
    // Read here, not on the thread: changes count from this call on. The lock keeps the thread from freeing the
    // folder before this is done with it.
    BOOL started = !watcher->stopping && read_changes(folder);
    DWORD error = watcher->stopping ? ERROR_INVALID_HANDLE : GetLastError();
    if (!started) watcher->folders = folder->next;
    ReleaseSRWLockExclusive(&watcher->lock);
    if (started) return number;
    CloseHandle(handle);
    free(folder);
    return tokenboard_fail(error);
}

int tokenboard_watcher_add(tokenboard_watcher *watcher, const wchar_t *path, int subtree) {
    HANDLE handle = tokenboard_open_path(path, FILE_LIST_DIRECTORY, FILE_FLAG_OVERLAPPED);
    return handle == INVALID_HANDLE_VALUE ? -1 : add(watcher, handle, subtree);
}

int tokenboard_watcher_add_descriptor(tokenboard_watcher *watcher, int directory) {
    HANDLE original = tokenboard_handle(directory);
    if (original == INVALID_HANDLE_VALUE) return -1;
    HANDLE handle = tokenboard_reopen(original, FILE_LIST_DIRECTORY, TRUE);
    return handle == INVALID_HANDLE_VALUE ? -1 : add(watcher, handle, FALSE);
}

void tokenboard_watcher_remove(tokenboard_watcher *watcher, int number) {
    AcquireSRWLockExclusive(&watcher->lock);
    for (struct folder *folder = watcher->folders; folder; folder = folder->next) {
        if (folder->number != number) continue;
        folder->removed = 1;
        CancelIoEx(folder->handle, NULL);
    }
    ReleaseSRWLockExclusive(&watcher->lock);
}

void tokenboard_watcher_stop(tokenboard_watcher *watcher) {
    AcquireSRWLockExclusive(&watcher->lock);
    watcher->stopping = 1;
    // Posted under the lock: once the thread has it, the watcher may be gone.
    PostQueuedCompletionStatus(watcher->port, 0, 0, NULL);
    ReleaseSRWLockExclusive(&watcher->lock);
}

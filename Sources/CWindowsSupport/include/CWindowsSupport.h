#ifndef TOKENBOARD_CWINDOWSSUPPORT_H
#define TOKENBOARD_CWINDOWSSUPPORT_H

#include <stddef.h>
#include <stdint.h>

// What the core takes from POSIX elsewhere, with the same guarantees. Needs Windows 10 version 1809 or newer.
//
// Files are C runtime descriptors. Unless stated otherwise a call returns a negative value or NULL when it fails and
// leaves the reason in `errno`. Paths are absolute, with backslashes. Names are one component inside an open
// directory, and are never followed when they are a symbolic link, a junction or another redirection: such a name
// fails with ELOOP.

// MARK: - Files

enum tokenboard_file_kind {
    tokenboard_file_kind_regular,
    tokenboard_file_kind_directory,
    tokenboard_file_kind_other
};

struct tokenboard_file_information {
    uint64_t device;
    uint64_t file_id_low;
    uint64_t file_id_high;
    /// 0 once the last name is gone.
    uint64_t link_count;
    int64_t size;
    int64_t allocated_size;
    /// In units of 100 ns since 1601.
    int64_t modified;
    enum tokenboard_file_kind kind;
    int is_read_only;
    /// Whether the access list lets in anyone but the user, the system and administrators.
    int is_open_to_others;
    int is_owned_by_user;
};

/// Opens a file for reading. No component of the path may be a redirection.
int tokenboard_open_file_path(const wchar_t *path);
/// Opens a directory. With `allow_links` only its last component may not be a redirection, otherwise none may.
int tokenboard_open_directory_path(const wchar_t *path, int allow_links);
int tokenboard_open_file(int directory, const wchar_t *name, int for_writing);
int tokenboard_open_directory(int directory, const wchar_t *name);
/// Creates a file only the user can use, open for reading and writing; EEXIST when the name is taken.
int tokenboard_create_file(int directory, const wchar_t *name);
int tokenboard_create_directory(int directory, const wchar_t *name);
int tokenboard_duplicate(int descriptor);
int tokenboard_close(int descriptor);

intptr_t tokenboard_read(int descriptor, void *buffer, size_t count, int64_t offset);
/// Writes at `offset`, or where the last write without one ended when it is negative.
intptr_t tokenboard_write(int descriptor, const void *bytes, size_t count, int64_t offset);
int tokenboard_truncate(int descriptor);
int tokenboard_sync(int descriptor);

int tokenboard_information(int descriptor, struct tokenboard_file_information *information);
int tokenboard_information_of_name(
    int directory, const wchar_t *name, struct tokenboard_file_information *information
);
int tokenboard_information_of_path(const wchar_t *path, struct tokenboard_file_information *information);
/// Lets only the user, the system and administrators in, and sets or clears the read-only attribute.
int tokenboard_make_private(int descriptor, int is_directory, int read_only);
/// Removes a name. The file stays readable for whoever has it open.
int tokenboard_remove(int directory, const wchar_t *name);
/// Renames within a directory. With `replace` an existing file is replaced, also while it is open; without, the
/// call fails with EEXIST.
int tokenboard_rename(int directory, const wchar_t *old_name, const wchar_t *new_name, int replace);
/// Calls `visit` with each name, not terminated, until it returns 0.
int tokenboard_list(
    int directory, int (*visit)(void *context, const wchar_t *name, size_t length), void *context
);
/// Writes the path an open file has now, which starts with `\\?\`. Returns its length, or what `capacity` must be.
int tokenboard_current_path(int descriptor, wchar_t *buffer, uint32_t capacity);
/// The same for what a path leads to, following redirections.
int tokenboard_resolved_path(const wchar_t *path, wchar_t *buffer, uint32_t capacity);

// MARK: - Hashing and randomness

typedef struct tokenboard_sha256 tokenboard_sha256;
tokenboard_sha256 *tokenboard_sha256_create(void);
tokenboard_sha256 *tokenboard_sha256_copy(tokenboard_sha256 *hash);
int tokenboard_sha256_update(tokenboard_sha256 *hash, const void *bytes, size_t count);
/// Can be called once.
int tokenboard_sha256_finish(tokenboard_sha256 *hash, uint8_t digest[32]);
void tokenboard_sha256_free(tokenboard_sha256 *hash);
/// Returns 0, or the system's error code.
int tokenboard_random(void *buffer, size_t count);

// MARK: - Folder changes

enum tokenboard_change {
    tokenboard_change_modified,
    tokenboard_change_appeared,
    tokenboard_change_vanished,
    /// More happened than could be kept; anything in the folder may have changed.
    tokenboard_change_overflow,
    /// The folder is no longer watched: it was removed or cannot be read any more.
    tokenboard_change_ended,
    /// Nothing changed: everything reported so far came together, and no more is waiting.
    tokenboard_change_pause
};

typedef void (*tokenboard_change_handler)(
    void *context, int folder, enum tokenboard_change change, int is_directory, const wchar_t *name, size_t length
);

/// Watches folders from one thread, which sleeps while nothing changes.
typedef struct tokenboard_watcher tokenboard_watcher;

/// `handle` runs on the watcher's thread, `release` last of all on it, some time after `tokenboard_watcher_stop`.
/// `name` is relative to the folder and not terminated. A folder is not reported as modified: that only says that
/// an entry in it was reported too.
tokenboard_watcher *tokenboard_watcher_create(
    tokenboard_change_handler handle, void (*release)(void *context), void *context
);
/// Starts watching a folder and returns a number for it. With `subtree` that covers every change to everything
/// below it, otherwise only names that appear in it or vanish from it.
int tokenboard_watcher_add(tokenboard_watcher *watcher, const wchar_t *path, int subtree);
int tokenboard_watcher_add_descriptor(tokenboard_watcher *watcher, int directory);
void tokenboard_watcher_remove(tokenboard_watcher *watcher, int folder);
/// The watcher must not be used after this.
void tokenboard_watcher_stop(tokenboard_watcher *watcher);

// MARK: - Pipes

/// One end of a named pipe. Reading, writing and closing may happen on different threads at once.
typedef struct tokenboard_pipe tokenboard_pipe;

/// Connects to the pipe `name` (`\\.\pipe\...`) of a program run by the same user: ENOENT when there is no such
/// pipe, EACCES when someone else serves it. The other end cannot act in the user's name.
tokenboard_pipe *tokenboard_pipe_connect(const wchar_t *name);
/// Creates a pipe that programs of the same user can connect to, once.
tokenboard_pipe *tokenboard_pipe_serve(const wchar_t *name);
int tokenboard_pipe_accept(tokenboard_pipe *pipe, int timeout_milliseconds);
/// Returns what was read, 0 when the other end is gone, or -1: ETIMEDOUT when nothing arrived in time. A negative
/// timeout waits forever.
intptr_t tokenboard_pipe_read(tokenboard_pipe *pipe, void *buffer, size_t count, int timeout_milliseconds);
intptr_t tokenboard_pipe_write(tokenboard_pipe *pipe, const void *bytes, size_t count);
/// Ends whatever waits on this end; every later call fails.
void tokenboard_pipe_shut_down(tokenboard_pipe *pipe);
/// Only when no call is running.
void tokenboard_pipe_free(tokenboard_pipe *pipe);

// MARK: - Child processes

/// A program and everything it starts, in one job that ends when this is freed or this program ends.
typedef struct tokenboard_process tokenboard_process;

/// Starts `application` without a window. It inherits only its standard handles: no input, output to a pipe, errors
/// nowhere. `environment` is a sorted block of `NAME=value` strings, each and the whole ended by a zero.
tokenboard_process *tokenboard_process_start(
    const wchar_t *application, wchar_t *command_line, wchar_t *environment
);
/// The pipe the program writes to; it belongs to the process.
tokenboard_pipe *tokenboard_process_output(tokenboard_process *process);
/// Waits for the program itself, not for what it started. Returns 1 when it has ended.
int tokenboard_process_wait(tokenboard_process *process, uint32_t milliseconds, int32_t *exit_code);
void tokenboard_process_kill(tokenboard_process *process);
void tokenboard_process_free(tokenboard_process *process);

// MARK: - Known folders

enum tokenboard_folder {
    tokenboard_folder_program_files,
    tokenboard_folder_local_app_data,
    tokenboard_folder_windows
};

/// Asks Windows rather than the environment, which any parent process can change. Same result as
/// `tokenboard_current_path`.
int tokenboard_known_folder(enum tokenboard_folder folder, wchar_t *buffer, uint32_t capacity);

#endif

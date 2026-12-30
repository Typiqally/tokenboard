#include "internal.h"

struct tokenboard_pipe {
    HANDLE handle;
    /// Set once this end is shut down, so that every wait ends.
    HANDLE closed;
    HANDLE read_done;
    HANDLE write_done;
};

void tokenboard_pipe_free(tokenboard_pipe *pipe) {
    if (pipe->handle && pipe->handle != INVALID_HANDLE_VALUE) CloseHandle(pipe->handle);
    if (pipe->closed) CloseHandle(pipe->closed);
    if (pipe->read_done) CloseHandle(pipe->read_done);
    if (pipe->write_done) CloseHandle(pipe->write_done);
    free(pipe);
}

static tokenboard_pipe *make_pipe(HANDLE handle) {
    tokenboard_pipe *pipe = calloc(1, sizeof *pipe);
    if (!pipe) {
        CloseHandle(handle);
        _set_errno(ENOMEM);
        return NULL;
    }
    pipe->handle = handle;
    pipe->closed = CreateEventW(NULL, TRUE, FALSE, NULL);
    pipe->read_done = CreateEventW(NULL, TRUE, FALSE, NULL);
    pipe->write_done = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!pipe->closed || !pipe->read_done || !pipe->write_done) {
        tokenboard_pipe_free(pipe);
        _set_errno(ENOMEM);
        return NULL;
    }
    return pipe;
}

static BOOL is_served_by_user(HANDLE handle) {
    ULONG identifier;
    if (!GetNamedPipeServerProcessId(handle, &identifier)) return FALSE;
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, identifier);
    if (!process) return FALSE;
    BOOL same = tokenboard_is_same_user(process);
    CloseHandle(process);
    return same;
}

tokenboard_pipe *tokenboard_pipe_connect(const wchar_t *name) {
    HANDLE handle = CreateFileW(
        name, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING,
        FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION, NULL
    );
    if (handle == INVALID_HANDLE_VALUE) {
        tokenboard_fail(GetLastError());
        return NULL;
    }
    if (!is_served_by_user(handle)) {
        CloseHandle(handle);
        _set_errno(EACCES);
        return NULL;
    }
    return make_pipe(handle);
}

tokenboard_pipe *tokenboard_pipe_serve(const wchar_t *name) {
    SECURITY_ATTRIBUTES security = {sizeof security, tokenboard_private_descriptor(FALSE), FALSE};
    if (!security.lpSecurityDescriptor) return NULL;
    HANDLE handle = CreateNamedPipeW(
        name, PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS, 1, 64 * 1024, 64 * 1024, 0,
        &security
    );
    if (handle == INVALID_HANDLE_VALUE) {
        tokenboard_fail(GetLastError());
        return NULL;
    }
    return make_pipe(handle);
}

/// Waits for an operation that `started` or failed with `error`. Returns the bytes it moved, or -1.
static intptr_t finish(tokenboard_pipe *pipe, OVERLAPPED *overlapped, BOOL started, DWORD error, int timeout) {
    if (!started && error != ERROR_IO_PENDING) {
        if (error == ERROR_BROKEN_PIPE) return 0;
        return tokenboard_fail(error);
    }
    HANDLE events[] = {overlapped->hEvent, pipe->closed};
    DWORD wait = WaitForMultipleObjects(2, events, FALSE, timeout < 0 ? INFINITE : (DWORD)timeout);
    if (wait != WAIT_OBJECT_0) CancelIoEx(pipe->handle, overlapped);
    // Also after a cancellation: the operation may use the caller's memory until it reports back, and may still
    // have succeeded.
    DWORD count = 0;
    if (GetOverlappedResult(pipe->handle, overlapped, &count, TRUE)) return count;
    error = GetLastError();
    if (error == ERROR_BROKEN_PIPE) return 0;
    if (error == ERROR_OPERATION_ABORTED) {
        _set_errno(wait == WAIT_TIMEOUT ? ETIMEDOUT : EPIPE);
        return -1;
    }
    return tokenboard_fail(error);
}

static BOOL is_closed(tokenboard_pipe *pipe) {
    if (WaitForSingleObject(pipe->closed, 0) != WAIT_OBJECT_0) return FALSE;
    _set_errno(EPIPE);
    return TRUE;
}

int tokenboard_pipe_accept(tokenboard_pipe *pipe, int timeout_milliseconds) {
    if (is_closed(pipe)) return -1;
    OVERLAPPED overlapped = {0};
    overlapped.hEvent = pipe->read_done;
    BOOL started = ConnectNamedPipe(pipe->handle, &overlapped);
    DWORD error = GetLastError();
    if (!started && error == ERROR_PIPE_CONNECTED) return 0;
    return finish(pipe, &overlapped, started, error, timeout_milliseconds) < 0 ? -1 : 0;
}

intptr_t tokenboard_pipe_read(tokenboard_pipe *pipe, void *buffer, size_t count, int timeout_milliseconds) {
    if (is_closed(pipe)) return -1;
    OVERLAPPED overlapped = {0};
    overlapped.hEvent = pipe->read_done;
    BOOL started = ReadFile(pipe->handle, buffer, count > MAXLONG ? MAXLONG : (DWORD)count, NULL, &overlapped);
    return finish(pipe, &overlapped, started, GetLastError(), timeout_milliseconds);
}

intptr_t tokenboard_pipe_write(tokenboard_pipe *pipe, const void *bytes, size_t count) {
    if (is_closed(pipe)) return -1;
    OVERLAPPED overlapped = {0};
    overlapped.hEvent = pipe->write_done;
    BOOL started = WriteFile(pipe->handle, bytes, count > MAXLONG ? MAXLONG : (DWORD)count, NULL, &overlapped);
    return finish(pipe, &overlapped, started, GetLastError(), -1);
}

void tokenboard_pipe_shut_down(tokenboard_pipe *pipe) {
    SetEvent(pipe->closed);
}

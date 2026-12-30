#include "internal.h"

#include <stdio.h>

struct tokenboard_process {
    HANDLE process;
    HANDLE job;
    tokenboard_pipe *output;
};

void tokenboard_process_free(tokenboard_process *process) {
    // Closing the job ends whatever is left in it.
    if (process->job) CloseHandle(process->job);
    if (process->process) CloseHandle(process->process);
    if (process->output) tokenboard_pipe_free(process->output);
    free(process);
}

static HANDLE make_job(void) {
    HANDLE job = CreateJobObjectW(NULL, NULL);
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
    limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    if (job && SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof limits)) return job;
    if (job) CloseHandle(job);
    return NULL;
}

/// A pipe under a name nobody can guess, and an end of it a child can inherit.
static tokenboard_pipe *make_output(HANDLE *child_end) {
    uint64_t random[2];
    wchar_t name[96];
    if (tokenboard_random(random, sizeof random)) {
        _set_errno(EIO);
        return NULL;
    }
    _snwprintf_s(
        name, _countof(name), _TRUNCATE, L"\\\\.\\pipe\\tokenboard-%016llx%016llx", (unsigned long long)random[0],
        (unsigned long long)random[1]
    );
    tokenboard_pipe *pipe = tokenboard_pipe_serve(name);
    if (!pipe) return NULL;
    SECURITY_ATTRIBUTES inheritable = {sizeof inheritable, NULL, TRUE};
    *child_end = CreateFileW(
        name, GENERIC_WRITE | FILE_READ_ATTRIBUTES, 0, &inheritable, OPEN_EXISTING,
        SECURITY_SQOS_PRESENT | SECURITY_ANONYMOUS, NULL
    );
    if (*child_end != INVALID_HANDLE_VALUE) return pipe;
    tokenboard_fail(GetLastError());
    tokenboard_pipe_free(pipe);
    return NULL;
}

static HANDLE open_nothing(DWORD access) {
    SECURITY_ATTRIBUTES inheritable = {sizeof inheritable, NULL, TRUE};
    return CreateFileW(L"NUL", access, FILE_SHARE_READ | FILE_SHARE_WRITE, &inheritable, OPEN_EXISTING, 0, NULL);
}

static BOOL start(
    tokenboard_process *process, const wchar_t *application, wchar_t *command_line, wchar_t *environment,
    HANDLE handles[3]
) {
    SIZE_T size = 0;
    InitializeProcThreadAttributeList(NULL, 2, 0, &size);
    LPPROC_THREAD_ATTRIBUTE_LIST attributes = malloc(size);
    if (!attributes) {
        SetLastError(ERROR_NOT_ENOUGH_MEMORY);
        return FALSE;
    }
    BOOL started = InitializeProcThreadAttributeList(attributes, 2, 0, &size);
    if (started) {
        STARTUPINFOEXW startup = {0};
        startup.StartupInfo.cb = sizeof startup;
        startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
        startup.StartupInfo.hStdInput = handles[0];
        startup.StartupInfo.hStdOutput = handles[1];
        startup.StartupInfo.hStdError = handles[2];
        startup.lpAttributeList = attributes;
        PROCESS_INFORMATION information;
        // Only the listed handles are inherited, whatever else is inheritable, and the program is in the job before
        // it runs, so nothing it starts can be outside.
        started = UpdateProcThreadAttribute(
                attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles, 3 * sizeof(HANDLE), NULL, NULL
            )
            && UpdateProcThreadAttribute(
                attributes, 0, PROC_THREAD_ATTRIBUTE_JOB_LIST, &process->job, sizeof(HANDLE), NULL, NULL
            )
            && CreateProcessW(
                application, command_line, NULL, NULL, TRUE,
                EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW, environment, NULL,
                &startup.StartupInfo, &information
            );
        DWORD error = GetLastError();
        if (started) {
            CloseHandle(information.hThread);
            process->process = information.hProcess;
        }
        DeleteProcThreadAttributeList(attributes);
        SetLastError(error);
    }
    free(attributes);
    return started;
}

tokenboard_process *tokenboard_process_start(
    const wchar_t *application, wchar_t *command_line, wchar_t *environment
) {
    tokenboard_process *process = calloc(1, sizeof *process);
    if (!process) {
        _set_errno(ENOMEM);
        return NULL;
    }
    HANDLE handles[3] = {INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE, INVALID_HANDLE_VALUE};
    BOOL started = FALSE;
    process->job = make_job();
    if (process->job) process->output = make_output(&handles[1]);
    if (process->output) {
        handles[0] = open_nothing(GENERIC_READ);
        handles[2] = open_nothing(GENERIC_WRITE);
        started = handles[0] != INVALID_HANDLE_VALUE && handles[2] != INVALID_HANDLE_VALUE
            && start(process, application, command_line, environment, handles);
        if (!started) tokenboard_fail(GetLastError());
    }
    // The child has its own copies; the pipe ends when the last of those does.
    for (int index = 0; index < 3; index++) {
        if (handles[index] != INVALID_HANDLE_VALUE) CloseHandle(handles[index]);
    }
    if (started) return process;
    int error = errno;
    tokenboard_process_free(process);
    _set_errno(error);
    return NULL;
}

tokenboard_pipe *tokenboard_process_output(tokenboard_process *process) {
    return process->output;
}

int tokenboard_process_wait(tokenboard_process *process, uint32_t milliseconds, int32_t *exit_code) {
    if (WaitForSingleObject(process->process, milliseconds) != WAIT_OBJECT_0) return 0;
    DWORD code = 0;
    GetExitCodeProcess(process->process, &code);
    *exit_code = (int32_t)code;
    return 1;
}

void tokenboard_process_kill(tokenboard_process *process) {
    TerminateJobObject(process->job, 1);
}

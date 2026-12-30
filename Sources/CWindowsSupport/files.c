#include "internal.h"

#include <aclapi.h>
#include <fcntl.h>
#include <io.h>
#include <sddl.h>
#include <stdio.h>
#include <string.h>
#include <winternl.h>

// Declared here because the Windows SDK keeps them for drivers; they are documented for programs too.
#ifndef OBJ_DONT_REPARSE
#define OBJ_DONT_REPARSE 0x00001000L
#endif
#ifndef FILE_OPEN_REPARSE_POINT
#define FILE_OPEN_REPARSE_POINT 0x00200000
#endif
#define STATUS_REPARSE_POINT_ENCOUNTERED_ ((NTSTATUS)0xC000050BL)
#define STATUS_FILE_IS_A_DIRECTORY_ ((NTSTATUS)0xC00000BAL)
#define STATUS_NOT_A_DIRECTORY_ ((NTSTATUS)0xC0000103L)
#define STATUS_DELETE_PENDING_ ((NTSTATUS)0xC0000056L)
#define STATUS_OBJECT_NAME_COLLISION_ ((NTSTATUS)0xC0000035L)
#define STATUS_INVALID_PARAMETER_ ((NTSTATUS)0xC000000DL)
#define STATUS_INVALID_INFO_CLASS_ ((NTSTATUS)0xC0000003L)
#define STATUS_NOT_SUPPORTED_ ((NTSTATUS)0xC00000BBL)

#define SET_DISPOSITION 13
#define SET_DISPOSITION_EX 64
#define SET_RENAME 10
#define SET_RENAME_EX 65

NTSYSAPI NTSTATUS NTAPI NtSetInformationFile(HANDLE, PIO_STATUS_BLOCK, PVOID, ULONG, ULONG);

struct rename_information {
    ULONG flags;
    HANDLE root;
    ULONG name_length;
    WCHAR name[1];
};

#define SHARE_ALL (FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
#define DIRECTORY_ACCESS (FILE_LIST_DIRECTORY | FILE_TRAVERSE | FILE_READ_ATTRIBUTES | READ_CONTROL)

// MARK: - Errors

int tokenboard_fail(DWORD error) {
    int code;
    switch (error) {
    case ERROR_FILE_NOT_FOUND:
    case ERROR_PATH_NOT_FOUND:
    case ERROR_BAD_NETPATH:
    case ERROR_BAD_NET_NAME:
    case ERROR_NOT_READY:
        code = ENOENT;
        break;
    case ERROR_ACCESS_DENIED:
    case ERROR_SHARING_VIOLATION:
    case ERROR_LOCK_VIOLATION:
        code = EACCES;
        break;
    case ERROR_ALREADY_EXISTS:
    case ERROR_FILE_EXISTS:
        code = EEXIST;
        break;
    case ERROR_DIRECTORY:
        code = ENOTDIR;
        break;
    case ERROR_INVALID_HANDLE:
        code = EBADF;
        break;
    case ERROR_INVALID_PARAMETER:
    case ERROR_INVALID_NAME:
    case ERROR_BAD_PATHNAME:
        code = EINVAL;
        break;
    case ERROR_NOT_ENOUGH_MEMORY:
    case ERROR_OUTOFMEMORY:
        code = ENOMEM;
        break;
    case ERROR_DISK_FULL:
    case ERROR_HANDLE_DISK_FULL:
        code = ENOSPC;
        break;
    case ERROR_WRITE_PROTECT:
        code = EROFS;
        break;
    case ERROR_PIPE_BUSY:
        code = EBUSY;
        break;
    default:
        code = EIO;
    }
    _set_errno(code);
    return -1;
}

static int fail_with_status(NTSTATUS status) {
    int code;
    switch (status) {
    case STATUS_REPARSE_POINT_ENCOUNTERED_:
        code = ELOOP;
        break;
    case STATUS_FILE_IS_A_DIRECTORY_:
        code = EISDIR;
        break;
    case STATUS_NOT_A_DIRECTORY_:
        code = ENOTDIR;
        break;
    case STATUS_OBJECT_NAME_COLLISION_:
        code = EEXIST;
        break;
    case STATUS_DELETE_PENDING_:
        code = ENOENT;
        break;
    default:
        return tokenboard_fail(RtlNtStatusToDosError(status));
    }
    _set_errno(code);
    return -1;
}

static void ignore_invalid_parameter(
    const wchar_t *expression, const wchar_t *function, const wchar_t *file, unsigned int line, uintptr_t reserved
) {
    (void)expression; (void)function; (void)file; (void)line; (void)reserved;
}

HANDLE tokenboard_handle(int descriptor) {
    if (descriptor < 0) {
        _set_errno(EBADF);
        return INVALID_HANDLE_VALUE;
    }
    // The C runtime ends the program when asked about a closed descriptor; POSIX reports it.
    _invalid_parameter_handler previous = _set_thread_local_invalid_parameter_handler(ignore_invalid_parameter);
    HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
    _set_thread_local_invalid_parameter_handler(previous);
    if (handle == INVALID_HANDLE_VALUE) _set_errno(EBADF);
    return handle;
}

static int descriptor_for(HANDLE handle) {
    int descriptor = _open_osfhandle((intptr_t)handle, _O_BINARY | _O_NOINHERIT);
    if (descriptor < 0) {
        CloseHandle(handle);
        _set_errno(EMFILE);
    }
    return descriptor;
}

// MARK: - Who may use a file

struct identity {
    /// The user, and the owner of what the user creates: administrators, when the program runs elevated.
    BYTE user[SECURITY_MAX_SID_SIZE];
    BYTE owner[SECURITY_MAX_SID_SIZE];
    BYTE system[SECURITY_MAX_SID_SIZE];
    BYTE administrators[SECURITY_MAX_SID_SIZE];
    BYTE owner_rights[SECURITY_MAX_SID_SIZE];
    PSECURITY_DESCRIPTOR private_file;
    PSECURITY_DESCRIPTOR private_directory;
};

static struct identity identity;
static INIT_ONCE identity_once = INIT_ONCE_STATIC_INIT;

static BOOL copy_token_sid(HANDLE token, TOKEN_INFORMATION_CLASS class, BYTE destination[SECURITY_MAX_SID_SIZE]) {
    union {
        TOKEN_USER user;
        TOKEN_OWNER owner;
        BYTE bytes[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE];
    } information;
    DWORD size;
    if (!GetTokenInformation(token, class, &information, sizeof information, &size)) return FALSE;
    PSID sid = class == TokenUser ? information.user.User.Sid : information.owner.Owner;
    return CopySid(SECURITY_MAX_SID_SIZE, destination, sid);
}

static BOOL well_known(WELL_KNOWN_SID_TYPE type, BYTE destination[SECURITY_MAX_SID_SIZE]) {
    DWORD size = SECURITY_MAX_SID_SIZE;
    return CreateWellKnownSid(type, NULL, destination, &size);
}

static PSECURITY_DESCRIPTOR make_private_descriptor(const wchar_t *user, BOOL for_directory) {
    // Protected, so nothing is inherited: full access for the system, administrators and the user.
    const wchar_t *inheritance = for_directory ? L"OICI" : L"";
    wchar_t text[512];
    _snwprintf_s(
        text, _countof(text), _TRUNCATE, L"D:P(A;%ls;FA;;;SY)(A;%ls;FA;;;BA)(A;%ls;FA;;;%ls)", inheritance,
        inheritance, inheritance, user
    );
    PSECURITY_DESCRIPTOR descriptor = NULL;
    ConvertStringSecurityDescriptorToSecurityDescriptorW(text, SDDL_REVISION_1, &descriptor, NULL);
    return descriptor;
}

static BOOL CALLBACK load_identity(PINIT_ONCE once, PVOID parameter, PVOID *context) {
    (void)once; (void)parameter; (void)context;
    HANDLE token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return FALSE;
    BOOL loaded = copy_token_sid(token, TokenUser, identity.user) && copy_token_sid(token, TokenOwner, identity.owner)
        && well_known(WinLocalSystemSid, identity.system)
        && well_known(WinBuiltinAdministratorsSid, identity.administrators)
        && well_known(WinCreatorOwnerRightsSid, identity.owner_rights);
    CloseHandle(token);
    LPWSTR user = NULL;
    if (!loaded || !ConvertSidToStringSidW(identity.user, &user)) return FALSE;
    identity.private_file = make_private_descriptor(user, FALSE);
    identity.private_directory = make_private_descriptor(user, TRUE);
    LocalFree(user);
    return identity.private_file && identity.private_directory;
}

static BOOL has_identity(void) {
    return InitOnceExecuteOnce(&identity_once, load_identity, NULL, NULL);
}

PSECURITY_DESCRIPTOR tokenboard_private_descriptor(BOOL for_directory) {
    if (!has_identity()) {
        _set_errno(EACCES);
        return NULL;
    }
    return for_directory ? identity.private_directory : identity.private_file;
}

BOOL tokenboard_is_same_user(HANDLE process) {
    HANDLE token;
    BYTE user[SECURITY_MAX_SID_SIZE];
    if (!has_identity() || !OpenProcessToken(process, TOKEN_QUERY, &token)) return FALSE;
    BOOL same = copy_token_sid(token, TokenUser, user) && EqualSid(user, identity.user);
    CloseHandle(token);
    return same;
}

static BOOL is_trusted(PSID sid) {
    return EqualSid(sid, identity.user) || EqualSid(sid, identity.system) || EqualSid(sid, identity.administrators)
        || EqualSid(sid, identity.owner_rights);
}

static BOOL is_open_to_others(PACL list) {
    // No list at all lets everyone in.
    if (!list) return TRUE;
    for (DWORD index = 0; index < list->AceCount; index++) {
        ACE_HEADER *entry;
        if (!GetAce(list, index, (void **)&entry)) return TRUE;
        if (entry->AceFlags & INHERIT_ONLY_ACE) continue;
        if (entry->AceType == ACCESS_DENIED_ACE_TYPE) continue;
        if (entry->AceType != ACCESS_ALLOWED_ACE_TYPE) return TRUE;
        if (!is_trusted((PSID)&((ACCESS_ALLOWED_ACE *)entry)->SidStart)) return TRUE;
    }
    return FALSE;
}

/// A file whose access list cannot be read, as on some network drives, counts as someone else's and open to all.
static void read_security(HANDLE handle, struct tokenboard_file_information *information) {
    PSID owner = NULL;
    PACL list = NULL;
    PSECURITY_DESCRIPTOR descriptor = NULL;
    information->is_owned_by_user = 0;
    information->is_open_to_others = 1;
    if (!has_identity()) return;
    DWORD result = GetSecurityInfo(
        handle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION, &owner, NULL, &list, NULL,
        &descriptor
    );
    if (result != ERROR_SUCCESS) return;
    if (owner) {
        information->is_owned_by_user = EqualSid(owner, identity.user) || EqualSid(owner, identity.owner);
    }
    information->is_open_to_others = is_open_to_others(list);
    LocalFree(descriptor);
}

// MARK: - Opening

/// Opens `name` below `directory`; it may have several components. An empty name opens the directory again.
static NTSTATUS open_below(
    HANDLE directory, const wchar_t *name, ACCESS_MASK access, ULONG object_flags, ULONG disposition, ULONG options,
    PSECURITY_DESCRIPTOR security, HANDLE *result
) {
    size_t length = wcslen(name) * sizeof(wchar_t);
    if (length > 0xFFFE) return STATUS_INVALID_PARAMETER_;
    UNICODE_STRING object_name = {(USHORT)length, (USHORT)length, (PWSTR)name};
    OBJECT_ATTRIBUTES attributes;
    InitializeObjectAttributes(&attributes, &object_name, OBJ_CASE_INSENSITIVE | object_flags, directory, security);
    IO_STATUS_BLOCK status_block;
    return NtCreateFile(
        result, access | SYNCHRONIZE, &attributes, &status_block, NULL, FILE_ATTRIBUTE_NORMAL, SHARE_ALL, disposition,
        options | FILE_SYNCHRONOUS_IO_NONALERT | FILE_OPEN_FOR_BACKUP_INTENT, NULL, 0
    );
}

static int is_component(const wchar_t *name) {
    if (!*name || !wcscmp(name, L".") || !wcscmp(name, L"..") || wcspbrk(name, L"\\/:")) {
        _set_errno(EINVAL);
        return 0;
    }
    return 1;
}

static int open_name(int directory, const wchar_t *name, ACCESS_MASK access, ULONG disposition, ULONG options,
    PSECURITY_DESCRIPTOR security) {
    HANDLE parent = tokenboard_handle(directory);
    if (parent == INVALID_HANDLE_VALUE || !is_component(name)) return -1;
    HANDLE handle;
    NTSTATUS status = open_below(parent, name, access, OBJ_DONT_REPARSE, disposition, options, security, &handle);
    return status < 0 ? fail_with_status(status) : descriptor_for(handle);
}

/// Opens the drive or share `path` starts with and returns what is left of the path.
static const wchar_t *open_root(const wchar_t *path, HANDLE *root) {
    wchar_t name[600];
    const wchar_t *rest;
    if (path[0] && path[1] == L':' && path[2] == L'\\') {
        rest = path + 3;
        _snwprintf_s(name, _countof(name), _TRUNCATE, L"\\\\?\\%lc:\\", path[0]);
    } else if (path[0] == L'\\' && path[1] == L'\\' && path[2] != L'?' && path[2] != L'.') {
        const wchar_t *share = wcschr(path + 2, L'\\');
        if (!share || !share[1]) {
            _set_errno(EINVAL);
            return NULL;
        }
        const wchar_t *end = wcschr(share + 1, L'\\');
        size_t length = end ? (size_t)(end - path) : wcslen(path);
        if (length > 512) {
            _set_errno(ENAMETOOLONG);
            return NULL;
        }
        rest = end ? end + 1 : path + length;
        _snwprintf_s(name, _countof(name), _TRUNCATE, L"\\\\?\\UNC%.*ls\\", (int)(length - 1), path + 1);
    } else {
        _set_errno(EINVAL);
        return NULL;
    }
    *root = CreateFileW(
        name, FILE_READ_ATTRIBUTES | FILE_TRAVERSE, SHARE_ALL, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL
    );
    if (*root == INVALID_HANDLE_VALUE) {
        tokenboard_fail(GetLastError());
        return NULL;
    }
    return rest;
}

static int open_without_links(const wchar_t *path, ACCESS_MASK access, ULONG options) {
    HANDLE root, handle;
    const wchar_t *rest = open_root(path, &root);
    if (!rest) return -1;
    // The drive letter is itself a link, one only the system can make, so the rest is opened below its handle.
    NTSTATUS status = open_below(root, rest, access, OBJ_DONT_REPARSE, FILE_OPEN, options, NULL, &handle);
    CloseHandle(root);
    return status < 0 ? fail_with_status(status) : descriptor_for(handle);
}

/// Whether the open file sends whoever opens it elsewhere. Compressed files and cloud placeholders are reparse
/// points too, but lead nowhere else.
static BOOL is_redirection(HANDLE handle) {
    FILE_ATTRIBUTE_TAG_INFO tag;
    return GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &tag, sizeof tag)
        && (tag.FileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) && IsReparseTagNameSurrogate(tag.ReparseTag);
}

/// `\\?\` and the path, which lifts the limit of 260 characters. The caller frees it.
static wchar_t *extended(const wchar_t *path) {
    size_t length = wcslen(path) + 16;
    wchar_t *result = malloc(length * sizeof(wchar_t));
    if (!result) {
        _set_errno(ENOMEM);
        return NULL;
    }
    if (path[0] == L'\\' && path[1] == L'\\') {
        _snwprintf_s(result, length, _TRUNCATE, L"\\\\?\\UNC%ls", path + 1);
    } else {
        _snwprintf_s(result, length, _TRUNCATE, L"\\\\?\\%ls", path);
    }
    return result;
}

HANDLE tokenboard_open_path(const wchar_t *path, DWORD access, DWORD flags) {
    wchar_t *name = extended(path);
    if (!name) return INVALID_HANDLE_VALUE;
    HANDLE handle = CreateFileW(
        name, access, SHARE_ALL, NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS | flags, NULL
    );
    if (handle == INVALID_HANDLE_VALUE) tokenboard_fail(GetLastError());
    free(name);
    return handle;
}

int tokenboard_open_file_path(const wchar_t *path) {
    return open_without_links(path, FILE_GENERIC_READ, FILE_NON_DIRECTORY_FILE);
}

int tokenboard_open_directory_path(const wchar_t *path, int allow_links) {
    if (!allow_links) return open_without_links(path, DIRECTORY_ACCESS, FILE_DIRECTORY_FILE);
    HANDLE handle = tokenboard_open_path(path, DIRECTORY_ACCESS | SYNCHRONIZE, FILE_FLAG_OPEN_REPARSE_POINT);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    BY_HANDLE_FILE_INFORMATION information;
    if (is_redirection(handle)) {
        CloseHandle(handle);
        _set_errno(ELOOP);
        return -1;
    }
    if (!GetFileInformationByHandle(handle, &information)
        || !(information.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) {
        CloseHandle(handle);
        _set_errno(ENOTDIR);
        return -1;
    }
    return descriptor_for(handle);
}

int tokenboard_open_file(int directory, const wchar_t *name, int for_writing) {
    ACCESS_MASK access = FILE_GENERIC_READ | (for_writing ? FILE_GENERIC_WRITE : 0);
    return open_name(directory, name, access, FILE_OPEN, FILE_NON_DIRECTORY_FILE, NULL);
}

int tokenboard_open_directory(int directory, const wchar_t *name) {
    return open_name(directory, name, DIRECTORY_ACCESS, FILE_OPEN, FILE_DIRECTORY_FILE, NULL);
}

int tokenboard_create_file(int directory, const wchar_t *name) {
    PSECURITY_DESCRIPTOR security = tokenboard_private_descriptor(FALSE);
    if (!security) return -1;
    return open_name(
        directory, name, FILE_GENERIC_READ | FILE_GENERIC_WRITE, FILE_CREATE,
        FILE_NON_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT, security
    );
}

int tokenboard_create_directory(int directory, const wchar_t *name) {
    PSECURITY_DESCRIPTOR security = tokenboard_private_descriptor(TRUE);
    if (!security) return -1;
    int created = open_name(
        directory, name, FILE_READ_ATTRIBUTES, FILE_CREATE, FILE_DIRECTORY_FILE | FILE_OPEN_REPARSE_POINT, security
    );
    return created < 0 ? -1 : tokenboard_close(created);
}

int tokenboard_duplicate(int descriptor) {
    HANDLE handle = tokenboard_handle(descriptor), copy;
    if (handle == INVALID_HANDLE_VALUE) return -1;
    if (!DuplicateHandle(GetCurrentProcess(), handle, GetCurrentProcess(), &copy, 0, FALSE, DUPLICATE_SAME_ACCESS)) {
        return tokenboard_fail(GetLastError());
    }
    return descriptor_for(copy);
}

int tokenboard_close(int descriptor) {
    if (tokenboard_handle(descriptor) == INVALID_HANDLE_VALUE) return -1;
    return _close(descriptor);
}

HANDLE tokenboard_reopen(HANDLE handle, DWORD access, BOOL overlapped) {
    // An empty name below the handle is the file itself. `ReOpenFile` would do for files, but refuses directories.
    UNICODE_STRING empty = {0};
    OBJECT_ATTRIBUTES attributes;
    InitializeObjectAttributes(&attributes, &empty, 0, handle, NULL);
    IO_STATUS_BLOCK status_block;
    HANDLE result;
    ULONG options = FILE_OPEN_REPARSE_POINT | FILE_OPEN_FOR_BACKUP_INTENT;
    if (!overlapped) options |= FILE_SYNCHRONOUS_IO_NONALERT;
    NTSTATUS status = NtCreateFile(
        &result, access | SYNCHRONIZE, &attributes, &status_block, NULL, 0, SHARE_ALL, FILE_OPEN, options, NULL, 0
    );
    if (status >= 0) return result;
    fail_with_status(status);
    return INVALID_HANDLE_VALUE;
}

// MARK: - Reading and writing

intptr_t tokenboard_read(int descriptor, void *buffer, size_t count, int64_t offset) {
    HANDLE handle = tokenboard_handle(descriptor);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    OVERLAPPED position = {0};
    position.Offset = (DWORD)offset;
    position.OffsetHigh = (DWORD)(offset >> 32);
    DWORD done = 0;
    if (!ReadFile(handle, buffer, count > MAXLONG ? MAXLONG : (DWORD)count, &done, &position)) {
        DWORD error = GetLastError();
        return error == ERROR_HANDLE_EOF ? 0 : tokenboard_fail(error);
    }
    return done;
}

intptr_t tokenboard_write(int descriptor, const void *bytes, size_t count, int64_t offset) {
    HANDLE handle = tokenboard_handle(descriptor);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    OVERLAPPED position = {0};
    position.Offset = (DWORD)offset;
    position.OffsetHigh = (DWORD)(offset >> 32);
    DWORD done = 0;
    if (!WriteFile(handle, bytes, count > MAXLONG ? MAXLONG : (DWORD)count, &done, offset < 0 ? NULL : &position)) {
        return tokenboard_fail(GetLastError());
    }
    return done;
}

int tokenboard_truncate(int descriptor) {
    HANDLE handle = tokenboard_handle(descriptor);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    FILE_END_OF_FILE_INFO end = {0};
    if (!SetFileInformationByHandle(handle, FileEndOfFileInfo, &end, sizeof end)) {
        return tokenboard_fail(GetLastError());
    }
    return 0;
}

int tokenboard_sync(int descriptor) {
    HANDLE handle = tokenboard_handle(descriptor);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    if (FlushFileBuffers(handle)) return 0;
    if (GetLastError() != ERROR_ACCESS_DENIED) return tokenboard_fail(GetLastError());
    // Flushing takes write access, which a directory is not opened with.
    HANDLE writable = tokenboard_reopen(handle, FILE_WRITE_DATA, FALSE);
    if (writable == INVALID_HANDLE_VALUE) return -1;
    BOOL flushed = FlushFileBuffers(writable);
    DWORD error = GetLastError();
    CloseHandle(writable);
    return flushed ? 0 : tokenboard_fail(error);
}

// MARK: - Looking and changing

static int read_information(HANDLE handle, struct tokenboard_file_information *information) {
    FILE_STANDARD_INFO standard;
    FILE_BASIC_INFO basic;
    FILE_ID_INFO file_id;
    if (!GetFileInformationByHandleEx(handle, FileStandardInfo, &standard, sizeof standard)
        || !GetFileInformationByHandleEx(handle, FileBasicInfo, &basic, sizeof basic)) {
        return tokenboard_fail(GetLastError());
    }
    if (GetFileInformationByHandleEx(handle, FileIdInfo, &file_id, sizeof file_id)) {
        information->device = file_id.VolumeSerialNumber;
        memcpy(&information->file_id_low, &file_id.FileId.Identifier[0], 8);
        memcpy(&information->file_id_high, &file_id.FileId.Identifier[8], 8);
    } else {
        // Network drives may only know the shorter form.
        BY_HANDLE_FILE_INFORMATION legacy;
        if (!GetFileInformationByHandle(handle, &legacy)) return tokenboard_fail(GetLastError());
        information->device = legacy.dwVolumeSerialNumber;
        information->file_id_low = ((uint64_t)legacy.nFileIndexHigh << 32) | legacy.nFileIndexLow;
        information->file_id_high = 0;
    }
    information->link_count = standard.DeletePending ? 0 : standard.NumberOfLinks;
    information->size = standard.EndOfFile.QuadPart;
    information->allocated_size = standard.AllocationSize.QuadPart;
    information->modified = basic.LastWriteTime.QuadPart;
    information->is_read_only = (basic.FileAttributes & FILE_ATTRIBUTE_READONLY) != 0;
    information->kind = is_redirection(handle) ? tokenboard_file_kind_other
        : standard.Directory ? tokenboard_file_kind_directory : tokenboard_file_kind_regular;
    read_security(handle, information);
    return 0;
}

int tokenboard_information(int descriptor, struct tokenboard_file_information *information) {
    HANDLE handle = tokenboard_handle(descriptor);
    return handle == INVALID_HANDLE_VALUE ? -1 : read_information(handle, information);
}

int tokenboard_information_of_name(
    int directory, const wchar_t *name, struct tokenboard_file_information *information
) {
    HANDLE parent = tokenboard_handle(directory), handle;
    if (parent == INVALID_HANDLE_VALUE || !is_component(name)) return -1;
    NTSTATUS status = open_below(
        parent, name, FILE_READ_ATTRIBUTES | READ_CONTROL, 0, FILE_OPEN, FILE_OPEN_REPARSE_POINT, NULL, &handle
    );
    if (status < 0) return fail_with_status(status);
    int result = read_information(handle, information);
    CloseHandle(handle);
    return result;
}

int tokenboard_information_of_path(const wchar_t *path, struct tokenboard_file_information *information) {
    HANDLE handle = tokenboard_open_path(path, FILE_READ_ATTRIBUTES | READ_CONTROL, FILE_FLAG_OPEN_REPARSE_POINT);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    int result = read_information(handle, information);
    CloseHandle(handle);
    return result;
}

int tokenboard_make_private(int descriptor, int is_directory, int read_only) {
    HANDLE handle = tokenboard_handle(descriptor);
    PSECURITY_DESCRIPTOR security = tokenboard_private_descriptor(is_directory);
    if (handle == INVALID_HANDLE_VALUE || !security) return -1;
    HANDLE writable = tokenboard_reopen(handle, WRITE_DAC | FILE_READ_ATTRIBUTES | FILE_WRITE_ATTRIBUTES, FALSE);
    if (writable == INVALID_HANDLE_VALUE) return -1;
    FILE_BASIC_INFO basic;
    BOOL changed = SetKernelObjectSecurity(writable, DACL_SECURITY_INFORMATION, security);
    if (changed && !is_directory) {
        changed = GetFileInformationByHandleEx(writable, FileBasicInfo, &basic, sizeof basic);
        DWORD attributes = (basic.FileAttributes & ~(DWORD)(FILE_ATTRIBUTE_READONLY | FILE_ATTRIBUTE_NORMAL))
            | (read_only ? FILE_ATTRIBUTE_READONLY : 0);
        // Zero leaves a time as it is, but would do the same for the attributes.
        ZeroMemory(&basic, sizeof basic);
        basic.FileAttributes = attributes ? attributes : FILE_ATTRIBUTE_NORMAL;
        changed = changed && SetFileInformationByHandle(writable, FileBasicInfo, &basic, sizeof basic);
    }
    DWORD error = GetLastError();
    CloseHandle(writable);
    return changed ? 0 : tokenboard_fail(error);
}

static BOOL lacks_posix_semantics(NTSTATUS status) {
    return status == STATUS_INVALID_PARAMETER_ || status == STATUS_INVALID_INFO_CLASS_
        || status == STATUS_NOT_SUPPORTED_;
}

int tokenboard_remove(int directory, const wchar_t *name) {
    HANDLE parent = tokenboard_handle(directory), handle;
    if (parent == INVALID_HANDLE_VALUE || !is_component(name)) return -1;
    NTSTATUS status = open_below(
        parent, name, DELETE, 0, FILE_OPEN, FILE_OPEN_REPARSE_POINT | FILE_NON_DIRECTORY_FILE, NULL, &handle
    );
    if (status < 0) return fail_with_status(status);
    // Delete, with POSIX semantics (the name goes at once), read-only files included.
    ULONG flags = 0x1 | 0x2 | 0x10;
    IO_STATUS_BLOCK status_block;
    status = NtSetInformationFile(handle, &status_block, &flags, sizeof flags, SET_DISPOSITION_EX);
    if (lacks_posix_semantics(status)) {
        BOOLEAN delete_file = TRUE;
        status = NtSetInformationFile(handle, &status_block, &delete_file, sizeof delete_file, SET_DISPOSITION);
    }
    CloseHandle(handle);
    return status < 0 ? fail_with_status(status) : 0;
}

int tokenboard_rename(int directory, const wchar_t *old_name, const wchar_t *new_name, int replace) {
    HANDLE parent = tokenboard_handle(directory), handle;
    if (parent == INVALID_HANDLE_VALUE || !is_component(old_name) || !is_component(new_name)) return -1;
    size_t length = wcslen(new_name) * sizeof(wchar_t);
    size_t size = offsetof(struct rename_information, name) + length + sizeof(wchar_t);
    struct rename_information *information = calloc(1, size);
    if (!information) {
        _set_errno(ENOMEM);
        return -1;
    }
    NTSTATUS status = open_below(parent, old_name, DELETE, 0, FILE_OPEN, FILE_OPEN_REPARSE_POINT, NULL, &handle);
    if (status < 0) {
        free(information);
        return fail_with_status(status);
    }
    // Replace, with POSIX semantics (also while the old file is open), read-only files included.
    information->flags = replace ? 0x1 | 0x2 | 0x40 : 0x2;
    information->root = parent;
    information->name_length = (ULONG)length;
    memcpy(information->name, new_name, length);
    IO_STATUS_BLOCK status_block;
    status = NtSetInformationFile(handle, &status_block, information, (ULONG)size, SET_RENAME_EX);
    if (lacks_posix_semantics(status)) {
        // The first byte is then the choice to replace. Not replacing is just as strict.
        information->flags = replace ? 1 : 0;
        status = NtSetInformationFile(handle, &status_block, information, (ULONG)size, SET_RENAME);
    }
    CloseHandle(handle);
    free(information);
    return status < 0 ? fail_with_status(status) : 0;
}

int tokenboard_list(
    int directory, int (*visit)(void *context, const wchar_t *name, size_t length), void *context
) {
    HANDLE handle = tokenboard_handle(directory);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    const DWORD size = 64 * 1024;
    BYTE *buffer = malloc(size);
    if (!buffer) {
        _set_errno(ENOMEM);
        return -1;
    }
    FILE_INFO_BY_HANDLE_CLASS request = FileFullDirectoryRestartInfo;
    int wants_more = 1;
    while (wants_more) {
        if (!GetFileInformationByHandleEx(handle, request, buffer, size)) {
            DWORD error = GetLastError();
            free(buffer);
            return error == ERROR_NO_MORE_FILES || error == ERROR_FILE_NOT_FOUND ? 0 : tokenboard_fail(error);
        }
        request = FileFullDirectoryInfo;
        FILE_FULL_DIR_INFO *entry = (FILE_FULL_DIR_INFO *)buffer;
        while (wants_more) {
            size_t length = entry->FileNameLength / sizeof(wchar_t);
            BOOL is_dots = entry->FileName[0] == L'.' && (length == 1 || (length == 2 && entry->FileName[1] == L'.'));
            if (!is_dots) wants_more = visit(context, entry->FileName, length);
            if (!entry->NextEntryOffset) break;
            entry = (FILE_FULL_DIR_INFO *)((BYTE *)entry + entry->NextEntryOffset);
        }
    }
    free(buffer);
    return 0;
}

// MARK: - Paths

static int final_path(HANDLE handle, wchar_t *buffer, uint32_t capacity) {
    DWORD length = GetFinalPathNameByHandleW(handle, buffer, capacity, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
    return length ? (int)length : tokenboard_fail(GetLastError());
}

int tokenboard_current_path(int descriptor, wchar_t *buffer, uint32_t capacity) {
    HANDLE handle = tokenboard_handle(descriptor);
    return handle == INVALID_HANDLE_VALUE ? -1 : final_path(handle, buffer, capacity);
}

int tokenboard_resolved_path(const wchar_t *path, wchar_t *buffer, uint32_t capacity) {
    // Behind `\\?\` a `..` would be a name, so it is worked out first.
    DWORD size = GetFullPathNameW(path, 0, NULL, NULL);
    if (!size) return tokenboard_fail(GetLastError());
    wchar_t *full = malloc(size * sizeof(wchar_t));
    if (!full) {
        _set_errno(ENOMEM);
        return -1;
    }
    DWORD written = GetFullPathNameW(path, size, full, NULL);
    if (!written || written >= size) {
        DWORD error = written ? ERROR_INVALID_NAME : GetLastError();
        free(full);
        return tokenboard_fail(error);
    }
    HANDLE handle = tokenboard_open_path(full, FILE_READ_ATTRIBUTES, 0);
    free(full);
    if (handle == INVALID_HANDLE_VALUE) return -1;
    int length = final_path(handle, buffer, capacity);
    CloseHandle(handle);
    return length;
}

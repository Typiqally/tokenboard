#include "internal.h"

#include <shlobj.h>

int tokenboard_known_folder(enum tokenboard_folder folder, wchar_t *buffer, uint32_t capacity) {
    const KNOWNFOLDERID *identifier = folder == tokenboard_folder_program_files ? &FOLDERID_ProgramFiles
        : folder == tokenboard_folder_local_app_data ? &FOLDERID_LocalAppData : &FOLDERID_Windows;
    PWSTR path = NULL;
    HRESULT result = SHGetKnownFolderPath(identifier, KF_FLAG_DONT_VERIFY, NULL, &path);
    if (FAILED(result)) {
        CoTaskMemFree(path);
        _set_errno(ENOENT);
        return -1;
    }
    size_t length = wcslen(path);
    if (length < capacity) memcpy(buffer, path, (length + 1) * sizeof(wchar_t));
    CoTaskMemFree(path);
    return (int)(length < capacity ? length : length + 1);
}

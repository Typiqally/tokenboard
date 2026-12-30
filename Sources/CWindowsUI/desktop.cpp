#include "ui.h"

#include <shellapi.h>
#include <shlobj.h>

#include <vector>

namespace {

Ref<IFileOpenDialog> open_picker;

/// A folder or file as the shell knows it; NULL when it is not there.
PIDLIST_ABSOLUTE item(const std::wstring &path) {
    PIDLIST_ABSOLUTE identifier = nullptr;
    return SUCCEEDED(SHParseDisplayName(path.c_str(), nullptr, &identifier, 0, nullptr)) ? identifier : nullptr;
}

} // namespace

int tbw_copy_text(const char *text) {
    std::wstring content = wide(text);
    size_t size = (content.size() + 1) * sizeof(wchar_t);
    // Another program may hold the clipboard for a moment.
    bool is_open = false;
    for (int attempt = 0; attempt < 5 && !is_open; attempt++) {
        if (attempt) Sleep(20);
        is_open = OpenClipboard(host_window()) != FALSE;
    }
    if (!is_open) return -1;
    bool worked = false;
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, size);
    if (memory) {
        memcpy(GlobalLock(memory), content.c_str(), size);
        GlobalUnlock(memory);
        // The clipboard owns the memory once it took it.
        worked = EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, memory);
        if (!worked) GlobalFree(memory);
    }
    CloseClipboard();
    return worked ? 0 : -1;
}

int tbw_open(const char *target) {
    SHELLEXECUTEINFOW request = {sizeof request};
    std::wstring name = wide(target);
    request.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_ASYNCOK;
    request.lpVerb = L"open";
    request.lpFile = name.c_str();
    request.nShow = SW_SHOWNORMAL;
    return ShellExecuteExW(&request) ? 0 : -1;
}

int tbw_reveal(const char *const *paths, size_t count) {
    std::vector<PIDLIST_ABSOLUTE> items;
    for (size_t index = 0; index < count; index++) {
        if (auto found = item(wide(paths[index]))) items.push_back(found);
    }
    if (items.empty()) return -1;
    PIDLIST_ABSOLUTE folder = ILCloneFull(items[0]);
    std::vector<PCUITEMID_CHILD> children;
    for (auto found : items) children.push_back(ILFindLastID(found));
    HRESULT result = folder && ILRemoveLastID(folder)
        ? SHOpenFolderAndSelectItems(folder, UINT(children.size()), children.data(), 0) : E_FAIL;
    ILFree(folder);
    for (auto found : items) ILFree(found);
    return SUCCEEDED(result) ? 0 : -1;
}

char *tbw_choose_folder(tbw_window *owner, const char *title, const char *button, const char *start) {
    if (open_picker) return nullptr;
    Ref<IFileOpenDialog> picker;
    if (FAILED(CoCreateInstance(
        CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IFileOpenDialog), picker.out_void()
    ))) return nullptr;
    FILEOPENDIALOGOPTIONS options = 0;
    picker->GetOptions(&options);
    // Tools keep their logs in folders that are hidden.
    picker->SetOptions(options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_FORCESHOWHIDDEN | FOS_DONTADDTORECENT);
    picker->SetTitle(wide(title).c_str());
    picker->SetOkButtonLabel(wide(button).c_str());
    Ref<IShellItem> folder;
    if (start && SUCCEEDED(SHCreateItemFromParsingName(wide(start).c_str(), nullptr, __uuidof(IShellItem), folder.out_void()))) {
        picker->SetFolder(folder.get());
    }
    open_picker = picker;
    HRESULT result = picker->Show(owner ? static_cast<HWND>(tbw_window_handle(owner)) : nullptr);
    open_picker.reset();
    Ref<IShellItem> chosen;
    PWSTR path = nullptr;
    if (FAILED(result) || FAILED(picker->GetResult(chosen.out()))
        || FAILED(chosen->GetDisplayName(SIGDN_FILESYSPATH, &path))) return nullptr;
    char *answer = narrow(path);
    CoTaskMemFree(path);
    return answer;
}

void tbw_cancel_choosing(void) {
    if (open_picker) open_picker->Close(HRESULT_FROM_WIN32(ERROR_CANCELLED));
}

char *tbw_registry_text(const char *key, const char *name) {
    std::wstring wide_key = wide(key), wide_name = wide(name);
    DWORD size = 0;
    if (RegGetValueW(HKEY_CURRENT_USER, wide_key.c_str(), wide_name.c_str(), RRF_RT_REG_SZ, nullptr, nullptr, &size)) {
        return nullptr;
    }
    std::wstring value(size / sizeof(wchar_t) + 1, L'\0');
    size = DWORD(value.size() * sizeof(wchar_t));
    if (RegGetValueW(
        HKEY_CURRENT_USER, wide_key.c_str(), wide_name.c_str(), RRF_RT_REG_SZ, nullptr, value.data(), &size
    )) return nullptr;
    return narrow(value.c_str());
}

int tbw_registry_set_text(const char *key, const char *name, const char *value) {
    std::wstring wide_key = wide(key), wide_name = wide(name);
    if (!value) {
        LSTATUS result = RegDeleteKeyValueW(HKEY_CURRENT_USER, wide_key.c_str(), wide_name.c_str());
        return result == ERROR_FILE_NOT_FOUND ? 0 : int(result);
    }
    std::wstring text = wide(value);
    return int(RegSetKeyValueW(
        HKEY_CURRENT_USER, wide_key.c_str(), wide_name.c_str(), REG_SZ, text.c_str(),
        DWORD((text.size() + 1) * sizeof(wchar_t))
    ));
}

int tbw_registry_bytes(const char *key, const char *name, uint8_t *buffer, int capacity) {
    DWORD size = DWORD(capacity);
    LSTATUS result = RegGetValueW(
        HKEY_CURRENT_USER, wide(key).c_str(), wide(name).c_str(), RRF_RT_REG_BINARY, nullptr, buffer, &size
    );
    return result == ERROR_SUCCESS ? int(size) : -1;
}

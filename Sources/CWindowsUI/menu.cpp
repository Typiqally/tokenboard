#include "ui.h"

#include <algorithm>
#include <cmath>

// Windows' own menus: they come with keyboard control, screen reader support and the look of the system.

struct tbw_menu {
    HMENU handle;
};

namespace {

/// A tab puts what follows at the other edge; `&` would underline the next letter.
std::wstring label(const char *title, const char *detail) {
    std::wstring text;
    for (wchar_t letter : wide(title)) {
        if (letter == L'&') text += L'&';
        text += letter;
    }
    if (detail && *detail) text += L"\t" + wide(detail);
    return text;
}

// Windows has no documented call for dark menus. These three, by number, are what File Explorer uses since 1809; a
// Windows without them shows light menus.
using SetPreferredAppMode = int(WINAPI *)(int);
using RefreshColorPolicy = void(WINAPI *)();
using FlushMenuThemes = void(WINAPI *)();
constexpr int allow_dark = 1;

FARPROC theme_function(WORD number) {
    static HMODULE themes = LoadLibraryExW(L"uxtheme.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32);
    return themes ? GetProcAddress(themes, MAKEINTRESOURCEA(number)) : nullptr;
}

/// Before 1903 number 135 was another function.
bool has_dark_menus() {
    using GetVersion = LONG(WINAPI *)(OSVERSIONINFOW *);
    OSVERSIONINFOW version = {sizeof version};
    auto get = reinterpret_cast<GetVersion>(
        reinterpret_cast<void *>(GetProcAddress(GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion"))
    );
    return get && get(&version) == 0 && version.dwBuildNumber >= 18362;
}

} // namespace

void prepare_dark_menus() {
    if (!has_dark_menus()) return;
    if (auto set = reinterpret_cast<SetPreferredAppMode>(reinterpret_cast<void *>(theme_function(135)))) set(allow_dark);
    refresh_dark_menus();
}

void refresh_dark_menus() {
    if (!has_dark_menus()) return;
    // Else a program that was running when the user chose dark goes on with what it knew.
    if (auto refresh = reinterpret_cast<RefreshColorPolicy>(reinterpret_cast<void *>(theme_function(104)))) refresh();
    if (auto flush = reinterpret_cast<FlushMenuThemes>(reinterpret_cast<void *>(theme_function(136)))) flush();
}

tbw_menu *tbw_menu_create(void) { return new tbw_menu{CreatePopupMenu()}; }

void tbw_menu_add_item(tbw_menu *menu, int identifier, const char *title, const char *detail, int flags) {
    UINT style = MF_STRING;
    if (flags & tbw_menu_checked) style |= MF_CHECKED;
    if (flags & tbw_menu_disabled) style |= MF_GRAYED;
    AppendMenuW(menu->handle, style, UINT_PTR(identifier), label(title, detail).c_str());
}

void tbw_menu_add_separator(tbw_menu *menu) { AppendMenuW(menu->handle, MF_SEPARATOR, 0, nullptr); }

void tbw_menu_add_submenu(tbw_menu *menu, const char *title, const char *detail, tbw_menu *submenu) {
    AppendMenuW(
        menu->handle, MF_STRING | MF_POPUP, reinterpret_cast<UINT_PTR>(submenu->handle), label(title, detail).c_str()
    );
    delete submenu;
}

int tbw_menu_show(tbw_menu *menu, tbw_window *window, tbw_rect beside) {
    HWND owner = window ? static_cast<HWND>(tbw_window_handle(window)) : host_window();
    TPMPARAMS uncovered = {sizeof uncovered, {}};
    if (window) {
        double scale = scale_of(owner);
        POINT origin = {};
        ClientToScreen(owner, &origin);
        beside = {origin.x + beside.x * scale, origin.y + beside.y * scale, beside.width * scale, beside.height * scale};
    }
    uncovered.rcExclude = {
        LONG(std::floor(beside.x)), LONG(std::floor(beside.y)), LONG(std::ceil(beside.x + beside.width)),
        LONG(std::ceil(beside.y + beside.height))
    };
    // The icon's menu stands clear of the whole taskbar, where the other icons are.
    HWND taskbar = window ? nullptr : FindWindowW(L"Shell_TrayWnd", nullptr);
    if (taskbar) GetWindowRect(taskbar, &uncovered.rcExclude);
    // Without this a menu of the tray icon stays open when the user clicks elsewhere.
    SetForegroundWindow(owner);
    // The letter of the key that opened it, which the menu would take for a choice.
    MSG letter;
    while (PeekMessageW(&letter, owner, WM_CHAR, WM_CHAR, PM_REMOVE)) {}
    UINT style = TPM_RETURNCMD | TPM_NONOTIFY | TPM_VERTICAL | (window ? TPM_RIGHTALIGN | TPM_TOPALIGN : TPM_RIGHTALIGN | TPM_BOTTOMALIGN);
    int chosen = TrackPopupMenuEx(
        menu->handle, style, int(std::ceil(beside.x + beside.width)),
        int(window ? std::ceil(beside.y + beside.height) : std::floor(beside.y)), owner, &uncovered
    );
    PostMessageW(owner, WM_NULL, 0, 0);
    DestroyMenu(menu->handle);
    delete menu;
    return chosen;
}

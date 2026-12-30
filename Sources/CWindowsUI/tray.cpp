#include "ui.h"

#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>

namespace {

constexpr UINT icon_identifier = 1;
constexpr ULONGLONG one_press = 150;

HICON shown_icon;
std::wstring shown_tip;
bool is_shown;

NOTIFYICONDATAW description() {
    NOTIFYICONDATAW data = {};
    data.cbSize = sizeof data;
    data.hWnd = host_window();
    data.uID = icon_identifier;
    return data;
}

void set_tip(NOTIFYICONDATAW *data, const std::wstring &tip) {
    // Cut short by Windows' limit, never in the middle of a pair.
    size_t length = std::min<size_t>(tip.size(), ARRAYSIZE(data->szTip) - 1);
    if (length < tip.size() && IS_HIGH_SURROGATE(tip[length - 1])) length--;
    wmemcpy(data->szTip, tip.data(), length);
    data->szTip[length] = 0;
}

/// Adds the icon, or changes the one that is there.
bool send() {
    NOTIFYICONDATAW data = description();
    data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
    data.uCallbackMessage = tray_message;
    data.hIcon = shown_icon;
    set_tip(&data, shown_tip);
    if (is_shown && Shell_NotifyIconW(NIM_MODIFY, &data)) return true;
    // Windows 11 keeps the first tooltip as the name of the icon, and tells it to screen readers before the current one.
    set_tip(&data, L"Tokenboard");
    // Adding fails for an icon that is there already: File Explorer can answer too late, and says it starts again when
    // only the scale of the screen changed.
    is_shown = Shell_NotifyIconW(NIM_ADD, &data) || Shell_NotifyIconW(NIM_MODIFY, &data);
    if (is_shown) {
        // Clicks and keys as Windows 10 and 11 send them, with the place of the icon.
        data.uVersion = NOTIFYICON_VERSION_4;
        Shell_NotifyIconW(NIM_SETVERSION, &data);
        set_tip(&data, shown_tip);
        Shell_NotifyIconW(NIM_MODIFY, &data);
    }
    return is_shown;
}

HICON make_icon(const uint32_t *pixels, int size) {
    BITMAPV5HEADER header = {};
    header.bV5Size = sizeof header;
    header.bV5Width = size;
    header.bV5Height = -size;
    header.bV5Planes = 1;
    header.bV5BitCount = 32;
    header.bV5Compression = BI_BITFIELDS;
    header.bV5RedMask = 0x00FF0000;
    header.bV5GreenMask = 0x0000FF00;
    header.bV5BlueMask = 0x000000FF;
    header.bV5AlphaMask = 0xFF000000;
    void *bits = nullptr;
    HDC screen = GetDC(nullptr);
    HBITMAP color = CreateDIBSection(screen, reinterpret_cast<BITMAPINFO *>(&header), DIB_RGB_COLORS, &bits, nullptr, 0);
    ReleaseDC(nullptr, screen);
    HBITMAP mask = CreateBitmap(size, size, 1, 1, nullptr);
    HICON icon = nullptr;
    if (color && mask) {
        memcpy(bits, pixels, static_cast<size_t>(size) * static_cast<size_t>(size) * sizeof *pixels);
        ICONINFO information = {TRUE, 0, 0, mask, color};
        icon = CreateIconIndirect(&information);
    }
    if (color) DeleteObject(color);
    if (mask) DeleteObject(mask);
    return icon;
}

tbw_rect points(const RECT &rect) {
    return {double(rect.left), double(rect.top), double(rect.right - rect.left), double(rect.bottom - rect.top)};
}

bool icon_frame(RECT *frame) {
    NOTIFYICONIDENTIFIER identifier = {sizeof identifier, host_window(), icon_identifier, {}};
    return SUCCEEDED(Shell_NotifyIconGetRect(&identifier, frame)) && frame->right > frame->left;
}

} // namespace

void tray_handle(WPARAM wparam, LPARAM lparam) {
    int x = GET_X_LPARAM(wparam), y = GET_Y_LPARAM(wparam);
    static ULONGLONG last_key;
    switch (LOWORD(lparam)) {
    case NIN_KEYSELECT:
        // Windows can send one press of Enter twice, which would open and close the window.
        if (GetTickCount64() - std::exchange(last_key, GetTickCount64()) < one_press) break;
        [[fallthrough]];
    case NIN_SELECT: send_event(tbw_event_tray_clicked, x, y); break;
    case WM_CONTEXTMENU: send_event(tbw_event_tray_menu, x, y); break;
    }
}

/// File Explorer started again, and knows no icon.
void tray_restore() {
    is_shown = false;
    if (shown_icon) send();
}

int tbw_tray_icon_size(void) {
    HWND taskbar = FindWindowW(L"Shell_TrayWnd", nullptr);
    UINT dpi = taskbar ? GetDpiForWindow(taskbar) : GetDpiForSystem();
    return GetSystemMetricsForDpi(SM_CXSMICON, dpi ? dpi : 96);
}

int tbw_tray_show(const uint32_t *pixels, int size, const char *tip) {
    HICON icon = make_icon(pixels, size);
    if (!icon) return -1;
    HICON previous = std::exchange(shown_icon, icon);
    shown_tip = wide(tip);
    bool worked = send();
    if (previous) DestroyIcon(previous);
    return worked ? 0 : -1;
}

void tbw_tray_remove(void) {
    if (!shown_icon) return;
    NOTIFYICONDATAW data = description();
    Shell_NotifyIconW(NIM_DELETE, &data);
    is_shown = false;
    DestroyIcon(std::exchange(shown_icon, nullptr));
}

int tbw_tray_is_pointed_at(void) {
    RECT icon;
    POINT pointer;
    return icon_frame(&icon) && GetCursorPos(&pointer) && PtInRect(&icon, pointer);
}

void tbw_tray_place(struct tbw_place *place) {
    RECT icon = {}, bar = {};
    bool is_known = icon_frame(&icon);
    HWND taskbar = FindWindowW(L"Shell_TrayWnd", nullptr);
    if (taskbar) GetWindowRect(taskbar, &bar);
    POINT point = {bar.right - 1, bar.bottom - 1};
    if (is_known) point = {(icon.left + icon.right) / 2, (icon.top + icon.bottom) / 2};
    MONITORINFO monitor = {sizeof monitor};
    GetMonitorInfoW(MonitorFromPoint(point, MONITOR_DEFAULTTOPRIMARY), &monitor);
    // Windows counts the room of a taskbar that hides itself as free.
    RECT &work = monitor.rcWork, covered;
    if (taskbar && IntersectRect(&covered, &work, &bar)) {
        const RECT &screen = monitor.rcMonitor;
        if (covered.right - covered.left >= covered.bottom - covered.top) {
            if (covered.top - screen.top > screen.bottom - covered.bottom) work.bottom = covered.top;
            else work.top = covered.bottom;
        } else if (covered.left - screen.left > screen.right - covered.right) work.right = covered.left;
        else work.left = covered.right;
    }
    place->screen = points(monitor.rcMonitor);
    place->work_area = points(monitor.rcWork);
    place->icon = is_known ? points(icon) : tbw_rect{};
    place->scale = scale_at(point);
}

#pragma once

#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef UNICODE
#define UNICODE
#endif
#define NOMINMAX
#include <windows.h>
#include <objbase.h>

#include <string>
#include <utility>

#include "CWindowsUI.h"

/// A counted reference to a COM object.
template <class T> class Ref {
public:
    Ref() = default;
    Ref(const Ref &other) : pointer(other.pointer) { if (pointer) pointer->AddRef(); }
    Ref(Ref &&other) noexcept : pointer(std::exchange(other.pointer, nullptr)) {}
    ~Ref() { reset(); }
    Ref &operator=(Ref other) noexcept { std::swap(pointer, other.pointer); return *this; }
    void reset() { if (T *old = std::exchange(pointer, nullptr)) old->Release(); }
    T *operator->() const { return pointer; }
    T *get() const { return pointer; }
    explicit operator bool() const { return pointer != nullptr; }
    /// For a call that returns an object.
    T **out() { reset(); return &pointer; }
    void **out_void() { return reinterpret_cast<void **>(out()); }

private:
    T *pointer = nullptr;
};

std::wstring wide(const char *text);
/// Allocated with `malloc`; NULL when it cannot be written as UTF-8.
char *narrow(const wchar_t *text);

HINSTANCE this_module();
/// The hidden window that receives what is meant for the whole app.
HWND host_window();
const std::wstring &app_identifier();
void send_event(enum tbw_event event, int x = 0, int y = 0);

/// Pixels per point on the screen with this window or this point.
double scale_of(HWND window);
double scale_at(POINT point);
/// Read again when the user changes it.
double text_scale();
void forget_text_scale();

/// What the tray icon's messages and a new taskbar need from the host window.
constexpr UINT tray_message = WM_APP + 1;
void tray_handle(WPARAM wparam, LPARAM lparam);
void tray_restore();

/// Whether menus follow the dark theme. Does nothing on a Windows that cannot.
void prepare_dark_menus();
void refresh_dark_menus();

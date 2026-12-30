#include "window.h"

#include <algorithm>
#include <cmath>

#include <commctrl.h>
#include <d2d1helper.h>
#include <dwmapi.h>
#include <uxtheme.h>
#include <wincodec.h>
#include <windowsx.h>

namespace {

const wchar_t *const window_class = L"Tokenboard.window";
int window_count;

// Known to Windows 11, and refused without harm by Windows 10.
constexpr DWORD dark_title_bar = 20, early_dark_title_bar = 19, corner_preference = 33, border_color = 34, caption_color = 35;
constexpr DWORD round_corners = 2;

COLORREF color_ref(tbw_color color) {
    auto byte = [](float value) { return BYTE(std::lround(std::clamp(value, 0.f, 1.f) * 255)); };
    return RGB(byte(color.red), byte(color.green), byte(color.blue));
}

DWORD style_of(tbw_window_kind kind) {
    return kind == tbw_window_popover ? WS_POPUP : WS_POPUP | WS_CAPTION | WS_SYSMENU;
}
DWORD extended_style_of(tbw_window_kind kind) {
    switch (kind) {
    case tbw_window_popover: return WS_EX_TOOLWINDOW | WS_EX_TOPMOST;
    case tbw_window_framed: return WS_EX_APPWINDOW;
    default: return WS_EX_DLGMODALFRAME;
    }
}

void paint(tbw_window *window) {
    PAINTSTRUCT area;
    BeginPaint(window->handle, &area);
    Graphics *libraries = graphics();
    RECT client;
    GetClientRect(window->handle, &client);
    if (libraries && client.right > 0 && client.bottom > 0) {
        float dpi = float(window->scale() * 96);
        if (!window->target) {
            // In software: a small window that rarely changes is not worth the memory of a graphics driver.
            libraries->drawing->CreateHwndRenderTarget(
                D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE, D2D1::PixelFormat(), dpi, dpi),
                D2D1::HwndRenderTargetProperties(window->handle, D2D1::SizeU(UINT32(client.right), UINT32(client.bottom))),
                window->target.out()
            );
        }
        if (window->target) {
            window->target->SetDpi(dpi, dpi);
            window->target->Resize(D2D1::SizeU(UINT32(client.right), UINT32(client.bottom)));
            window->target->BeginDraw();
            window->draw(window->target.get());
            if (window->target->EndDraw() == D2DERR_RECREATE_TARGET) {
                window->target.reset();
                InvalidateRect(window->handle, nullptr, FALSE);
            }
        }
    }
    EndPaint(window->handle, &area);
}

int modifiers() {
    int held = 0;
    if (GetKeyState(VK_SHIFT) < 0) held |= tbw_modifier_shift;
    if (GetKeyState(VK_CONTROL) < 0) held |= tbw_modifier_control;
    if (GetKeyState(VK_MENU) < 0) held |= tbw_modifier_alt;
    return held;
}

void point_at(tbw_window *window, tbw_pointer kind, LPARAM lparam) {
    double scale = window->scale();
    window->handler.pointer(
        window->handler.context, kind, GET_X_LPARAM(lparam) / scale, GET_Y_LPARAM(lparam) / scale
    );
}

LRESULT CALLBACK procedure(HWND handle, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == WM_NCCREATE) {
        auto *created = static_cast<tbw_window *>(reinterpret_cast<CREATESTRUCTW *>(lparam)->lpCreateParams);
        created->handle = handle;
        SetWindowLongPtrW(handle, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(created));
    }
    auto *window = reinterpret_cast<tbw_window *>(GetWindowLongPtrW(handle, GWLP_USERDATA));
    if (!window) return DefWindowProcW(handle, message, wparam, lparam);
    const tbw_window_handler &handler = window->handler;
    switch (message) {
    case WM_PAINT: paint(window); return 0;
    case WM_ERASEBKGND: return 1;
    case WM_SIZE: InvalidateRect(handle, nullptr, FALSE); return 0;
    case WM_MOUSEMOVE:
        if (!window->follows_pointer) {
            TRACKMOUSEEVENT track = {sizeof track, TME_LEAVE, handle, 0};
            window->follows_pointer = TrackMouseEvent(&track) != FALSE;
        }
        point_at(window, tbw_pointer_moved, lparam);
        return 0;
    case WM_MOUSELEAVE:
        window->follows_pointer = false;
        handler.pointer(handler.context, tbw_pointer_left, 0, 0);
        return 0;
    case WM_LBUTTONDOWN:
        SetCapture(handle);
        point_at(window, tbw_pointer_pressed, lparam);
        return 0;
    case WM_LBUTTONUP:
        // Before the capture ends, which cancels a press that is still on.
        point_at(window, tbw_pointer_released, lparam);
        if (GetCapture() == handle) ReleaseCapture();
        return 0;
    case WM_CAPTURECHANGED: handler.pointer(handler.context, tbw_pointer_cancelled, 0, 0); return 0;
    case WM_MOUSEWHEEL: {
        UINT lines = 3;
        SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
        double line = 20;
        handler.scrolled(
            handler.context, double(GET_WHEEL_DELTA_WPARAM(wparam)) / WHEEL_DELTA * line * std::min(lines, 10u)
        );
        return 0;
    }
    case WM_KEYDOWN:
    case WM_SYSKEYDOWN:
        // A key held down presses once.
        if ((lparam & (1 << 30)) && (wparam == VK_RETURN || wparam == VK_SPACE || wparam == VK_ESCAPE)) return 0;
        if (handler.key(handler.context, int(wparam), modifiers())) return 0;
        break;
    // Keys the app used would beep here.
    case WM_CHAR: return 0;
    case WM_ACTIVATE:
        handler.activated(handler.context, LOWORD(wparam) != WA_INACTIVE);
        // Windows gives it the keyboard.
        break;
    case WM_CLOSE: handler.close(handler.context); return 0;
    case WM_DPICHANGED: {
        window->target.reset();
        const RECT *frame = reinterpret_cast<const RECT *>(lparam);
        SetWindowPos(
            handle, nullptr, frame->left, frame->top, frame->right - frame->left, frame->bottom - frame->top,
            SWP_NOZORDER | SWP_NOACTIVATE
        );
        handler.scale_changed(handler.context);
        return 0;
    }
    case WM_GETOBJECT:
        if (LRESULT answer = answer_screen_reader(window, wparam, lparam)) return answer;
        break;
    }
    return DefWindowProcW(handle, message, wparam, lparam);
}

/// Pixels a framed window needs around its content.
RECT frame_around(tbw_window *window, double width, double height) {
    double scale = window->scale();
    RECT frame = {0, 0, LONG(std::ceil(width * scale)), LONG(std::ceil(height * scale))};
    AdjustWindowRectExForDpi(
        &frame, style_of(window->kind), FALSE, extended_style_of(window->kind), GetDpiForWindow(window->handle)
    );
    return frame;
}

RECT work_area_of(HWND window) {
    MONITORINFO monitor = {sizeof monitor};
    GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor);
    return monitor.rcWork;
}

/// Puts a new window on the screen the user works on, before that screen's room and scale are read.
void choose_screen(tbw_window *window) {
    if (window->was_placed) return;
    POINT pointer = {};
    HWND owner = GetWindow(window->handle, GW_OWNER);
    MONITORINFO monitor = {sizeof monitor};
    GetCursorPos(&pointer);
    GetMonitorInfoW(
        owner ? MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST) : MonitorFromPoint(pointer, MONITOR_DEFAULTTOPRIMARY),
        &monitor
    );
    SetWindowPos(
        window->handle, nullptr, monitor.rcWork.left, monitor.rcWork.top, 0, 0, SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOSIZE
    );
}

TTTOOLINFOW tool_of(tbw_window *window) {
    TTTOOLINFOW tool = {};
    // The size older versions of the control know, for a program without a manifest.
    tool.cbSize = TTTOOLINFOW_V1_SIZE;
    tool.hwnd = window->handle;
    tool.uFlags = TTF_SUBCLASS;
    tool.uId = 1;
    tool.lpszText = window->tip.data();
    return tool;
}

void add_tooltip(tbw_window *window) {
    INITCOMMONCONTROLSEX controls = {sizeof controls, ICC_BAR_CLASSES};
    InitCommonControlsEx(&controls);
    window->tooltip = CreateWindowExW(
        WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_NOPREFIX | TTS_ALWAYSTIP, CW_USEDEFAULT, CW_USEDEFAULT,
        CW_USEDEFAULT, CW_USEDEFAULT, window->handle, nullptr, this_module(), nullptr
    );
    TTTOOLINFOW tool = tool_of(window);
    SendMessageW(window->tooltip, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&tool));
}

} // namespace

void tbw_window::draw(ID2D1RenderTarget *on) {
    on->SetTransform(D2D1::IdentityMatrix());
    on->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    on->Clear(D2D1::ColorF(background.red, background.green, background.blue));
    tbw_canvas canvas = {on, {}};
    handler.draw(handler.context, &canvas);
}

tbw_window *tbw_window_create(
    enum tbw_window_kind kind, const char *title, tbw_window *owner, struct tbw_window_handler handler
) {
    static bool is_registered = [] {
        WNDCLASSW description = {};
        description.style = CS_HREDRAW | CS_VREDRAW;
        description.lpfnWndProc = procedure;
        description.hInstance = this_module();
        description.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        description.lpszClassName = window_class;
        return RegisterClassW(&description) != 0;
    }();
    if (!is_registered) return nullptr;
    auto *window = new tbw_window;
    window->kind = kind;
    window->handler = handler;
    window->accessible = std::make_shared<Accessible>();
    window->accessible->handler = handler;
    window->accessible->title = wide(title);
    CreateWindowExW(
        extended_style_of(kind), window_class, window->accessible->title.c_str(), style_of(kind), 0, 0, 0, 0,
        owner ? owner->handle : nullptr, nullptr, this_module(), window
    );
    if (!window->handle) { delete window; return nullptr; }
    window_count++;
    window->accessible->window = window->handle;
    if (kind == tbw_window_popover) {
        DwmSetWindowAttribute(window->handle, corner_preference, &round_corners, sizeof round_corners);
        // The shadow every window with a frame has.
        MARGINS margins = {0, 0, 0, 1};
        DwmExtendFrameIntoClientArea(window->handle, &margins);
    }
    add_tooltip(window);
    if (owner && owner->dialogs++ == 0) EnableWindow(owner->handle, FALSE);
    return window;
}

void tbw_window_destroy(tbw_window *window) {
    if (!window) return;
    disconnect_screen_readers(window);
    SetWindowLongPtrW(window->handle, GWLP_USERDATA, 0);
    window->accessible->window = nullptr;
    window->target.reset();
    if (window->tooltip) DestroyWindow(window->tooltip);
    // Before this one goes, or Windows would bring some other program forward.
    if (HWND handle = GetWindow(window->handle, GW_OWNER)) {
        auto *owner = reinterpret_cast<tbw_window *>(GetWindowLongPtrW(handle, GWLP_USERDATA));
        if (owner && --owner->dialogs == 0) EnableWindow(handle, TRUE);
    }
    DestroyWindow(window->handle);
    if (window->icon) DestroyIcon(window->icon);
    delete window;
    if (--window_count == 0) release_graphics();
}

void *tbw_window_handle(tbw_window *window) { return window->handle; }

void tbw_window_move(tbw_window *window, tbw_rect frame) {
    SetWindowPos(
        window->handle, nullptr, int(std::lround(frame.x)), int(std::lround(frame.y)), int(std::lround(frame.width)),
        int(std::lround(frame.height)), SWP_NOZORDER | SWP_NOACTIVATE
    );
}

void tbw_window_fit(tbw_window *window, double width, double height) {
    choose_screen(window);
    RECT frame = frame_around(window, width, height), area = work_area_of(window->handle), now;
    GetWindowRect(window->handle, &now);
    LONG w = frame.right - frame.left, h = frame.bottom - frame.top;
    LONG x = now.left, y = now.top;
    if (!window->was_placed) {
        x = area.left + (area.right - area.left - w) / 2;
        y = area.top + (area.bottom - area.top - h) / 2;
        window->was_placed = true;
    }
    // A window that grows stays on the screen.
    x = std::max(area.left, std::min(x, area.right - w));
    y = std::max(area.top, std::min(y, area.bottom - h));
    SetWindowPos(window->handle, nullptr, x, y, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
}

double tbw_window_available_height(tbw_window *window) {
    choose_screen(window);
    RECT area = work_area_of(window->handle), frame = frame_around(window, 0, 0);
    return (area.bottom - area.top - (frame.bottom - frame.top)) / window->scale();
}

void tbw_window_show(tbw_window *window) {
    ShowWindow(window->handle, SW_SHOW);
    // The dialog that waits for an answer, if there is one.
    HWND front = GetLastActivePopup(window->handle);
    SetForegroundWindow(front);
    if (front == window->handle) SetFocus(front);
}

void tbw_window_set_title(tbw_window *window, const char *title) {
    window->accessible->title = wide(title);
    SetWindowTextW(window->handle, window->accessible->title.c_str());
}

void tbw_window_set_icon(tbw_window *window, const uint32_t *pixels, int size) {
    HBITMAP mask = CreateBitmap(size, size, 1, 1, nullptr), color = CreateBitmap(size, size, 1, 32, pixels);
    ICONINFO information = {TRUE, 0, 0, mask, color};
    HICON icon = mask && color ? CreateIconIndirect(&information) : nullptr;
    if (mask) DeleteObject(mask);
    if (color) DeleteObject(color);
    if (!icon) return;
    SendMessageW(window->handle, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(icon));
    if (HICON previous = std::exchange(window->icon, icon)) DestroyIcon(previous);
}

void tbw_window_use_dark(tbw_window *window, int is_dark, tbw_color background) {
    window->background = background;
    BOOL dark = is_dark != 0;
    // Windows 10 before 2004 knows it by another number.
    if (FAILED(DwmSetWindowAttribute(window->handle, dark_title_bar, &dark, sizeof dark))) {
        DwmSetWindowAttribute(window->handle, early_dark_title_bar, &dark, sizeof dark);
    }
    if (window->kind != tbw_window_popover) {
        COLORREF color = color_ref(background);
        DwmSetWindowAttribute(window->handle, caption_color, &color, sizeof color);
    }
    SetWindowTheme(window->tooltip, dark ? L"DarkMode_Explorer" : nullptr, nullptr);
    tbw_window_redraw(window);
}

void tbw_window_redraw(tbw_window *window) { InvalidateRect(window->handle, nullptr, FALSE); }

int tbw_window_is_active(tbw_window *window) { return GetActiveWindow() == window->handle && GetForegroundWindow() == window->handle; }

void tbw_window_set_tip(tbw_window *window, const char *text, tbw_rect rect) {
    std::wstring tip = wide(text);
    if (tip == window->tip && tip.empty()) return;
    bool is_new = tip != window->tip;
    window->tip = std::move(tip);
    TTTOOLINFOW tool = tool_of(window);
    double scale = window->scale();
    if (!window->tip.empty()) {
        tool.rect = {
            LONG(rect.x * scale), LONG(rect.y * scale), LONG((rect.x + rect.width) * scale),
            LONG((rect.y + rect.height) * scale)
        };
    }
    SendMessageW(window->tooltip, TTM_SETMAXTIPWIDTH, 0, LPARAM(320 * scale));
    SendMessageW(window->tooltip, TTM_NEWTOOLRECTW, 0, reinterpret_cast<LPARAM>(&tool));
    if (!is_new) return;
    SendMessageW(window->tooltip, TTM_POP, 0, 0);
    SendMessageW(window->tooltip, TTM_UPDATETIPTEXTW, 0, reinterpret_cast<LPARAM>(&tool));
}

int tbw_window_save_picture(tbw_window *window, const char *path) {
    Graphics *libraries = graphics();
    RECT client;
    GetClientRect(window->handle, &client);
    Ref<IWICImagingFactory> images;
    Ref<IWICBitmap> bitmap;
    Ref<ID2D1RenderTarget> target;
    if (!libraries || FAILED(CoCreateInstance(
        CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IWICImagingFactory), images.out_void()
    )) || FAILED(images->CreateBitmap(
        UINT(client.right), UINT(client.bottom), GUID_WICPixelFormat32bppPBGRA, WICBitmapCacheOnLoad, bitmap.out()
    ))) return -1;
    float dpi = float(window->scale() * 96);
    if (FAILED(libraries->drawing->CreateWicBitmapRenderTarget(
        bitmap.get(), D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE, D2D1::PixelFormat(), dpi, dpi), target.out()
    ))) return -1;
    target->BeginDraw();
    window->draw(target.get());
    if (FAILED(target->EndDraw())) return -1;
    Ref<IWICStream> stream;
    Ref<IWICBitmapEncoder> encoder;
    Ref<IWICBitmapFrameEncode> frame;
    bool worked = SUCCEEDED(images->CreateStream(stream.out()))
        && SUCCEEDED(stream->InitializeFromFilename(wide(path).c_str(), GENERIC_WRITE))
        && SUCCEEDED(images->CreateEncoder(GUID_ContainerFormatPng, nullptr, encoder.out()))
        && SUCCEEDED(encoder->Initialize(stream.get(), WICBitmapEncoderNoCache))
        && SUCCEEDED(encoder->CreateNewFrame(frame.out(), nullptr)) && SUCCEEDED(frame->Initialize(nullptr))
        && SUCCEEDED(frame->WriteSource(bitmap.get(), nullptr)) && SUCCEEDED(frame->Commit())
        && SUCCEEDED(encoder->Commit());
    return worked ? 0 : -1;
}

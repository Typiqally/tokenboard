#include "ui.h"

#include <shellapi.h>
#include <shellscalingapi.h>
#include <wtsapi32.h>

#include <cstdio>
#include <vector>

// The two calls Foundation's run loop serves the main queue with; they are not documented, so `SystemPartsTests`
// checks them with each version of Swift.
extern "C" void *_dispatch_get_main_queue_handle_4CF(void);
extern "C" void _dispatch_main_queue_callback_4CF(void *message);

namespace {

constexpr UINT serve_message = WM_APP + 2;
constexpr UINT post_message = WM_APP + 3;
constexpr UINT program_ended_message = WM_APP + 4;
/// How long the app may take to close its files when the user signs out; Windows allows five seconds.
constexpr ULONGLONG ending_limit = 4500;

HWND host;
std::wstring identifier;
tbw_event_handler handle_event;
void *event_context;
UINT taskbar_created, open_again, shell_hook;
HANDLE queue_wait, instance;
bool is_serving, was_asked_to_serve, has_quit;
int quit_status;
double user_text_scale;
std::wstring watched_program;
/// The watched program while it runs, and the wait for its end.
HANDLE followed_program, end_wait;

void serve_main_queue() {
    // A menu opened by a task would come back here, and the queue cannot be served twice at once.
    if (is_serving) { was_asked_to_serve = true; return; }
    is_serving = true;
    _dispatch_main_queue_callback_4CF(nullptr);
    is_serving = false;
    if (std::exchange(was_asked_to_serve, false)) PostMessageW(host, serve_message, 0, 0);
}

/// On a thread of Windows' own, which sleeps until the queue has work.
void CALLBACK queue_has_work(void *, BOOLEAN) { PostMessageW(host, serve_message, 0, 0); }

/// Whether `window` belongs to the program the app waits for.
bool is_watched(HWND window) {
    DWORD process = 0;
    GetWindowThreadProcessId(window, &process);
    HANDLE handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process);
    if (!handle) return false;
    wchar_t path[MAX_PATH * 2];
    DWORD length = ARRAYSIZE(path);
    BOOL known = QueryFullProcessImageNameW(handle, 0, path, &length);
    CloseHandle(handle);
    if (!known) return false;
    const wchar_t *name = wcsrchr(path, L'\\');
    int wanted = int(watched_program.size());
    return name && int(wcslen(name + 1)) >= wanted
        && CompareStringOrdinal(name + 1, wanted, watched_program.c_str(), wanted, TRUE) == CSTR_EQUAL;
}

/// On a thread of Windows' own, which sleeps until the program ends.
void CALLBACK program_has_ended(void *program, BOOLEAN) {
    PostMessageW(host, program_ended_message, reinterpret_cast<WPARAM>(program), 0);
}

void unfollow_program() {
    if (end_wait) UnregisterWaitEx(std::exchange(end_wait, nullptr), INVALID_HANDLE_VALUE);
    if (followed_program) CloseHandle(std::exchange(followed_program, nullptr));
}

/// Waits for the end of the program `window` belongs to.
void follow_program(HWND window) {
    if (followed_program) return;
    DWORD process = 0;
    GetWindowThreadProcessId(window, &process);
    followed_program = OpenProcess(SYNCHRONIZE, FALSE, process);
    if (followed_program && !RegisterWaitForSingleObject(
        &end_wait, followed_program, program_has_ended, followed_program, INFINITE, WT_EXECUTEONLYONCE | WT_EXECUTEINWAITTHREAD
    )) {
        end_wait = nullptr;
        unfollow_program();
    }
}

BOOL CALLBACK follow_if_watched(HWND window, LPARAM) {
    if (!is_watched(window)) return TRUE;
    follow_program(window);
    return FALSE;
}

/// The app writes what it has; without an answer the session ends anyway, and the ledger's journal keeps it whole.
void end_session() {
    send_event(tbw_event_ending);
    ULONGLONG start = GetTickCount64();
    while (!has_quit && GetTickCount64() - start < ending_limit) tbw_pump(50);
    // The pump took the message that wakes the loop.
    if (has_quit) PostMessageW(host, WM_NULL, 0, 0);
}

LRESULT CALLBACK host_procedure(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    if (message == taskbar_created && taskbar_created) { tray_restore(); return 0; }
    if (message == open_again && open_again) { send_event(tbw_event_opened_again); return 0; }
    if (message == shell_hook && shell_hook) {
        HWND created = reinterpret_cast<HWND>(lparam);
        if ((wparam & 0x7FFF) == HSHELL_WINDOWCREATED && !watched_program.empty() && is_watched(created)) {
            follow_program(created);
            send_event(tbw_event_program_appeared);
        }
        return 0;
    }
    switch (message) {
    case serve_message: serve_main_queue(); return 0;
    case post_message: reinterpret_cast<tbw_callback>(wparam)(reinterpret_cast<void *>(lparam)); return 0;
    case program_ended_message:
        if (followed_program && reinterpret_cast<HANDLE>(wparam) == followed_program) {
            unfollow_program();
            send_event(tbw_event_program_ended);
        }
        return 0;
    case tray_message: tray_handle(wparam, lparam); return 0;
    case WM_TIMECHANGE: send_event(tbw_event_time_changed); return 0;
    case WM_POWERBROADCAST:
        if (wparam == PBT_APMRESUMEAUTOMATIC) { send_event(tbw_event_time_changed); send_event(tbw_event_woke); }
        return TRUE;
    case WM_WTSSESSION_CHANGE:
        if (wparam == WTS_SESSION_LOCK) send_event(tbw_event_locked);
        if (wparam == WTS_SESSION_UNLOCK) send_event(tbw_event_unlocked);
        return 0;
    case WM_SETTINGCHANGE:
    case WM_THEMECHANGED:
    case WM_SYSCOLORCHANGE:
    case WM_DPICHANGED:
    case WM_DISPLAYCHANGE:
        forget_text_scale();
        refresh_dark_menus();
        send_event(tbw_event_appearance_changed);
        return 0;
    case WM_CLOSE: send_event(tbw_event_ending); return 0;
    case WM_QUERYENDSESSION: return TRUE;
    case WM_ENDSESSION:
        if (wparam) end_session();
        return 0;
    }
    return DefWindowProcW(window, message, wparam, lparam);
}

} // namespace

std::wstring wide(const char *text) {
    if (!text || !*text) return {};
    int length = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (length <= 1) return {};
    std::wstring result(static_cast<size_t>(length - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, result.data(), length);
    return result;
}

char *narrow(const wchar_t *text) {
    int length = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    char *result = length > 0 ? static_cast<char *>(malloc(static_cast<size_t>(length))) : nullptr;
    if (result) WideCharToMultiByte(CP_UTF8, 0, text, -1, result, length, nullptr, nullptr);
    return result;
}

HINSTANCE this_module() { return GetModuleHandleW(nullptr); }
HWND host_window() { return host; }
const std::wstring &app_identifier() { return identifier; }

void send_event(enum tbw_event event, int x, int y) {
    if (handle_event) handle_event(event_context, event, x, y);
}

double text_scale() {
    if (user_text_scale > 0) return user_text_scale;
    DWORD percent = 100, size = sizeof percent;
    RegGetValueW(
        HKEY_CURRENT_USER, L"Software\\Microsoft\\Accessibility", L"TextScaleFactor", RRF_RT_REG_DWORD, nullptr,
        &percent, &size
    );
    // Windows offers 100 to 225.
    user_text_scale = percent >= 100 && percent <= 225 ? percent / 100.0 : 1;
    return user_text_scale;
}

void forget_text_scale() { user_text_scale = 0; }

double scale_of(HWND window) { return GetDpiForWindow(window) / 96.0 * text_scale(); }

double scale_at(POINT point) {
    UINT x = 96, y = 96;
    GetDpiForMonitor(MonitorFromPoint(point, MONITOR_DEFAULTTOPRIMARY), MDT_EFFECTIVE_DPI, &x, &y);
    return x / 96.0 * text_scale();
}

int tbw_claim_single_instance(const char *name, int asks_to_open) {
    std::wstring wide_name = wide(name);
    // In the session's own namespace: someone else signed in to this computer runs their own copy.
    instance = CreateMutexW(nullptr, FALSE, (L"Local\\" + wide_name).c_str());
    // Without a mutex there is no telling; better two copies than none.
    if (!instance || GetLastError() != ERROR_ALREADY_EXISTS) return 0;
    if (asks_to_open) {
        // The first copy may still be on its way to its window.
        for (int attempt = 0; attempt < 20; attempt++) {
            if (HWND running = FindWindowW((wide_name + L".host").c_str(), nullptr)) {
                DWORD process = 0;
                GetWindowThreadProcessId(running, &process);
                AllowSetForegroundWindow(process);
                PostMessageW(running, RegisterWindowMessageW((wide_name + L".open").c_str()), 0, 0);
                break;
            }
            Sleep(100);
        }
    }
    CloseHandle(instance);
    instance = nullptr;
    return 1;
}

int tbw_end_running_instance(const char *name, uint32_t milliseconds) {
    HWND running = FindWindowW((wide(name) + L".host").c_str(), nullptr);
    if (!running) return 0;
    DWORD process = 0;
    GetWindowThreadProcessId(running, &process);
    HANDLE handle = OpenProcess(SYNCHRONIZE, FALSE, process);
    if (!handle) return IsWindow(running) ? -1 : 0;
    PostMessageW(running, WM_CLOSE, 0, 0);
    DWORD outcome = WaitForSingleObject(handle, milliseconds);
    CloseHandle(handle);
    return outcome == WAIT_OBJECT_0 ? 0 : -1;
}

void tbw_use_callers_console(void) {
    // Output that goes to a file or another program already works.
    DWORD type = GetFileType(GetStdHandle(STD_OUTPUT_HANDLE));
    if (type == FILE_TYPE_DISK || type == FILE_TYPE_PIPE || !AttachConsole(ATTACH_PARENT_PROCESS)) return;
    FILE *stream;
    freopen_s(&stream, "CONOUT$", "w", stdout);
}

int tbw_start(const char *name, tbw_event_handler handler, void *context) {
    identifier = wide(name);
    handle_event = handler;
    event_context = context;
    if (host) return 0;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (FAILED(OleInitialize(nullptr))) return -1;
    prepare_dark_menus();

    std::wstring window_class = identifier + L".host";
    WNDCLASSW description = {};
    description.lpfnWndProc = host_procedure;
    description.hInstance = this_module();
    description.lpszClassName = window_class.c_str();
    if (!RegisterClassW(&description)) return -1;
    taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
    open_again = RegisterWindowMessageW((identifier + L".open").c_str());
    // Not a message-only window: those miss what Windows tells every window, such as a new time zone.
    host = CreateWindowExW(
        WS_EX_TOOLWINDOW, window_class.c_str(), L"Tokenboard", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, this_module(), nullptr
    );
    if (!host) return -1;
    WTSRegisterSessionNotification(host, NOTIFY_FOR_THIS_SESSION);
    return 0;
}

int tbw_run(void) {
    if (!RegisterWaitForSingleObject(
        &queue_wait, _dispatch_get_main_queue_handle_4CF(), queue_has_work, nullptr, INFINITE, WT_EXECUTEINWAITTHREAD
    )) return -1;
    // For what was queued before anyone waited.
    PostMessageW(host, serve_message, 0, 0);
    MSG message;
    while (!has_quit && GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    UnregisterWaitEx(queue_wait, INVALID_HANDLE_VALUE);
    tbw_tray_remove();
    has_quit = false;
    return quit_status;
}

void tbw_quit(int status) {
    quit_status = status;
    has_quit = true;
    // An open menu has a loop of its own.
    EndMenu();
    PostMessageW(host, WM_NULL, 0, 0);
}

void tbw_post(tbw_callback callback, void *context) {
    PostMessageW(host, post_message, reinterpret_cast<WPARAM>(callback), reinterpret_cast<LPARAM>(context));
}

void tbw_pump(uint32_t milliseconds) {
    MsgWaitForMultipleObjectsEx(0, nullptr, milliseconds, QS_ALLINPUT, MWMO_INPUTAVAILABLE);
    MSG message;
    while (PeekMessageW(&message, nullptr, 0, 0, PM_REMOVE)) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
}

struct tbw_timer {
    tbw_callback callback;
    void *context;
};

static void CALLBACK timer_fired(HWND, UINT, UINT_PTR identifier, DWORD) {
    // The callback may stop the timer.
    tbw_timer timer = *reinterpret_cast<tbw_timer *>(identifier);
    timer.callback(timer.context);
}

tbw_timer *tbw_timer_start(uint32_t milliseconds, uint32_t tolerance, tbw_callback callback, void *context) {
    auto *timer = new tbw_timer{callback, context};
    SetCoalescableTimer(host, reinterpret_cast<UINT_PTR>(timer), milliseconds, timer_fired, tolerance);
    return timer;
}

void tbw_timer_stop(tbw_timer *timer) {
    if (!timer) return;
    KillTimer(host, reinterpret_cast<UINT_PTR>(timer));
    // One that fired already may still be waiting in line.
    MSG message;
    std::vector<MSG> others;
    while (PeekMessageW(&message, host, WM_TIMER, WM_TIMER, PM_REMOVE)) {
        if (message.wParam != reinterpret_cast<WPARAM>(timer)) others.push_back(message);
    }
    for (const MSG &other : others) PostMessageW(host, WM_TIMER, other.wParam, other.lParam);
    delete timer;
}

void tbw_watch_for_program(const char *name) {
    bool was_watching = !watched_program.empty();
    watched_program = wide(name);
    if (watched_program.empty() == !was_watching) return;
    if (was_watching) {
        DeregisterShellHookWindow(host);
        unfollow_program();
    } else {
        shell_hook = RegisterWindowMessageW(L"SHELLHOOK");
        RegisterShellHookWindow(host);
        // It may run already, perhaps with its window hidden.
        EnumWindows(follow_if_watched, 0);
    }
}

static tbw_color system_color(int index) {
    COLORREF color = GetSysColor(index);
    return {GetRValue(color) / 255.f, GetGValue(color) / 255.f, GetBValue(color) / 255.f, 1};
}

/// 1, Windows' own default, when the user never chose.
static bool prefers_light(const wchar_t *name) {
    DWORD value = 1, size = sizeof value;
    RegGetValueW(
        HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", name, RRF_RT_REG_DWORD,
        nullptr, &value, &size
    );
    return value != 0;
}

void tbw_read_appearance(struct tbw_appearance *appearance) {
    HIGHCONTRASTW contrast = {sizeof contrast};
    SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof contrast, &contrast, 0);
    BOOL moves = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &moves, 0);
    appearance->has_high_contrast = (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
    appearance->is_dark = !prefers_light(L"AppsUseLightTheme");
    // Windows before 1903 has only a dark taskbar and no such value.
    DWORD light = 0, size = sizeof light;
    RegGetValueW(
        HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"SystemUsesLightTheme",
        RRF_RT_REG_DWORD, nullptr, &light, &size
    );
    appearance->is_taskbar_dark = light == 0;
    appearance->shows_motion = moves;
    appearance->text_scale = text_scale();
    appearance->window = system_color(COLOR_WINDOW);
    appearance->text = system_color(COLOR_WINDOWTEXT);
    appearance->disabled = system_color(COLOR_GRAYTEXT);
    appearance->highlight = system_color(COLOR_HIGHLIGHT);
    appearance->highlight_text = system_color(COLOR_HIGHLIGHTTEXT);
    appearance->button = system_color(COLOR_BTNFACE);
    appearance->button_text = system_color(COLOR_BTNTEXT);
}

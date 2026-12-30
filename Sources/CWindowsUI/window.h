#pragma once
#include "drawing.h"

#include <memory>

/// What a screen reader is told about one element. Pixels are worked out when it asks, as the window may have moved.
struct Element {
    int32_t identifier, parent;
    tbw_role role;
    int states;
    std::wstring name, help;
    tbw_rect frame;
};

/// Shared with the objects handed to screen readers, which can outlive the window.
struct Accessible {
    HWND window = nullptr;
    tbw_window_handler handler = {};
    std::wstring title;
    std::vector<Element> elements;
    int32_t focus = 0;

    const Element *find(int32_t identifier) const;
};

struct tbw_window {
    HWND handle = nullptr;
    tbw_window_kind kind;
    tbw_window_handler handler;
    Ref<ID2D1HwndRenderTarget> target;
    HWND tooltip = nullptr;
    std::wstring tip;
    HICON icon = nullptr;
    tbw_color background = {1, 1, 1, 1};
    bool was_placed = false, follows_pointer = false;
    /// Those that wait for an answer; the window takes no input until the last is gone.
    int dialogs = 0;
    std::shared_ptr<Accessible> accessible;

    double scale() const { return scale_of(handle); }
    void draw(ID2D1RenderTarget *on);
};

LRESULT answer_screen_reader(tbw_window *window, WPARAM wparam, LPARAM lparam);
void disconnect_screen_readers(tbw_window *window);

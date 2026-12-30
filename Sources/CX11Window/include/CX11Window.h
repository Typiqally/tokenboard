#ifndef TOKENBOARD_CX11_WINDOW_H
#define TOKENBOARD_CX11_WINDOW_H

#include <stdbool.h>

// What GTK 4 leaves to X11: where a window stands. In C and apart from CGtk, because X11's headers define words such as
// Bool, Window and None that Swift files should not see. Sizes and places are in GTK's units; `window` is a GtkWindow
// that is realized. Without X11 the first function says so and the others do nothing.

typedef struct {
    int x, y, width, height;
} TBArea;

typedef struct {
    TBArea screen;
    /// Without the desktop's bars.
    TBArea free;
    bool has_pointer;
    int pointer_x, pointer_y;
} TBScreen;

/// Has GTK take X11 where the desktop offers it. Call before GTK starts; what the user set in GDK_BACKEND stays.
void tb_x11_prefer(void);

bool tb_x11_is_used(void);

/// The screen the pointer is on, or the first one when `reads_pointer` is false.
bool tb_x11_find_screen(bool reads_pointer, TBScreen *found);

/// Moves the window's visible top left corner, which its shadow reaches past.
void tb_x11_move(void *window, int x, int y);

/// Where that corner is.
bool tb_x11_position(void *window, int *x, int *y);

/// Whether the taskbar and the overview list the window.
void tb_x11_set_listed(void *window, bool is_listed);

#endif

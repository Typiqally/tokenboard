#ifndef TOKENBOARD_CWINDOWSUI_H
#define TOKENBOARD_CWINDOWSUI_H

#include <stddef.h>
#include <stdint.h>

// The parts of Windows the app is drawn with. Everything here runs on the main thread, text is UTF-8, and lengths are
// in points: 1/96 inch at the scale of the screen and the text size the user chose. No Windows type appears here, so
// the Swift side can be checked on any system.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct tbw_rect { double x, y, width, height; } tbw_rect;
typedef struct tbw_color { float red, green, blue, alpha; } tbw_color;
typedef void (*tbw_callback)(void *context);

// MARK: - The app and its loop

enum tbw_event {
    /// The clock, the time zone or the day may have changed.
    tbw_event_time_changed,
    tbw_event_woke,
    tbw_event_locked,
    tbw_event_unlocked,
    /// Light or dark, contrast, text size or the taskbar.
    tbw_event_appearance_changed,
    /// Another start of the app asks this one to show itself.
    tbw_event_opened_again,
    /// The user signs out, or an installer wants the app closed. The app should call `tbw_quit` within seconds.
    tbw_event_ending,
    tbw_event_tray_clicked,
    tbw_event_tray_menu,
    /// A program the app watches for showed a window; see `tbw_watch_for_program`.
    tbw_event_program_appeared,
    /// The program that showed it has ended.
    tbw_event_program_ended
};
typedef void (*tbw_event_handler)(void *context, enum tbw_event event, int x, int y);

/// Returns 0 when this is the only running copy. Otherwise the running one is told to open, if `asks_to_open`.
int tbw_claim_single_instance(const char *identifier, int asks_to_open);
/// Asks the copy that runs to finish what it writes and end, and waits for it. 0 when none runs any more.
int tbw_end_running_instance(const char *name, uint32_t milliseconds);
/// Lets a program without a console write to the one it was started from.
void tbw_use_callers_console(void);
/// Prepares the process and starts serving Swift's main queue. Returns 0 when it worked.
int tbw_start(const char *identifier, tbw_event_handler handler, void *context);
/// Runs until `tbw_quit`. Serves the main queue in menus and pickers too, which run loops of their own.
int tbw_run(void);
void tbw_quit(int status);
/// Runs `callback` from the loop and outside every task, where a menu or a picker may hold up the caller.
void tbw_post(tbw_callback callback, void *context);
/// Waits at most `milliseconds` for one event and handles what is there; for tests.
void tbw_pump(uint32_t milliseconds);

typedef struct tbw_timer tbw_timer;
/// Windows may be `tolerance` late, to wake the computer once for several timers.
tbw_timer *tbw_timer_start(uint32_t milliseconds, uint32_t tolerance, tbw_callback callback, void *context);
void tbw_timer_stop(tbw_timer *timer);

/// Reports when a program whose file name starts like this shows a window; NULL stops. Windows tells of new windows, so nothing
/// is polled.
void tbw_watch_for_program(const char *name);

// MARK: - The user's choices

struct tbw_appearance {
    int is_dark;
    /// The taskbar has its own choice of light or dark.
    int is_taskbar_dark;
    int has_high_contrast;
    int shows_motion;
    double text_scale;
    /// The colours of a high contrast theme.
    tbw_color window, text, disabled, highlight, highlight_text, button, button_text;
};
void tbw_read_appearance(struct tbw_appearance *appearance);

// MARK: - The tray icon

/// Pixels for a small icon on the taskbar's screen.
int tbw_tray_icon_size(void);
/// Adds the icon or changes it. `pixels` are `size` rows of BGRA, not premultiplied. Returns 0 when Windows took it.
int tbw_tray_show(const uint32_t *pixels, int size, const char *tip);
void tbw_tray_remove(void);
/// Whether the mouse is on the icon.
int tbw_tray_is_pointed_at(void);

/// Where the popover can stand, in pixels.
struct tbw_place {
    tbw_rect screen;
    /// Without the taskbar, also one that hides itself.
    tbw_rect work_area;
    /// Empty when the icon is hidden behind the arrow.
    tbw_rect icon;
    /// Pixels per point.
    double scale;
};
void tbw_tray_place(struct tbw_place *place);

// MARK: - Drawing

typedef struct tbw_canvas tbw_canvas;

enum tbw_segment_kind {
    tbw_segment_move,
    tbw_segment_line,
    tbw_segment_cubic,
    /// x and y radius, rotation in degrees, large arc, clockwise, end x, end y.
    tbw_segment_arc,
    tbw_segment_close
};
struct tbw_segment { enum tbw_segment_kind kind; float values[7]; };
struct tbw_stop { float position; tbw_color color; };

void tbw_canvas_fill_rounded(tbw_canvas *canvas, tbw_rect rect, double radius, tbw_color color);
void tbw_canvas_stroke_rounded(tbw_canvas *canvas, tbw_rect rect, double radius, double width, tbw_color color);
/// One stop fills with its colour, more with a gradient from one point to the other.
void tbw_canvas_fill_path(
    tbw_canvas *canvas, const struct tbw_segment *segments, size_t count, int even_odd,
    const struct tbw_stop *stops, size_t stop_count, double x0, double y0, double x1, double y1
);
void tbw_canvas_stroke_path(
    tbw_canvas *canvas, const struct tbw_segment *segments, size_t count, double width, tbw_color color
);
/// Moves and scales what follows, until `tbw_canvas_pop_transform`.
void tbw_canvas_push_transform(tbw_canvas *canvas, double x, double y, double scale);
void tbw_canvas_pop_transform(tbw_canvas *canvas);
void tbw_canvas_push_clip(tbw_canvas *canvas, tbw_rect rect);
void tbw_canvas_pop_clip(tbw_canvas *canvas);
void tbw_canvas_push_opacity(tbw_canvas *canvas, tbw_rect rect, double opacity);
void tbw_canvas_pop_opacity(tbw_canvas *canvas);

/// Lets this program use the fonts in a file; the computer's own list stays as it is. Before the first window opens.
void tbw_add_font(const char *path);

struct tbw_font {
    /// A family of the added fonts. Without it, text takes Windows' own font.
    const char *family;
    double size;
    double line_height;
    /// From the top of a line to what its letters stand on.
    double baseline;
    /// 400 is regular, 600 is semibold.
    int weight;
    /// Added between letters.
    double tracking;
};
struct tbw_text_size { double width, height; };

/// Text laid out once and drawn many times.
typedef struct tbw_text tbw_text;
/// A negative `width` is unlimited. Text that does not fit continues on the next line, or ends in an ellipsis.
tbw_text *tbw_text_create(const char *text, struct tbw_font font, double width, int wraps);
struct tbw_text_size tbw_text_measure(const tbw_text *text);
/// Whether the added fonts have this family.
int tbw_has_font(const char *family);
void tbw_text_free(tbw_text *text);
void tbw_canvas_draw_text(tbw_canvas *canvas, const tbw_text *text, double x, double y, int underlined, tbw_color color);

// MARK: - Windows

typedef struct tbw_window tbw_window;

enum tbw_window_kind {
    /// Without a title bar, above other windows and out of the taskbar.
    tbw_window_popover,
    /// With the system's title bar.
    tbw_window_framed,
    /// Framed, and in front of the window it belongs to, which waits for it.
    tbw_window_dialog
};
enum tbw_pointer { tbw_pointer_moved, tbw_pointer_left, tbw_pointer_pressed, tbw_pointer_released, tbw_pointer_cancelled };
enum tbw_modifier { tbw_modifier_shift = 1, tbw_modifier_control = 2, tbw_modifier_alt = 4 };
enum tbw_action { tbw_action_press, tbw_action_focus };

struct tbw_window_handler {
    void *context;
    void (*draw)(void *context, tbw_canvas *canvas);
    void (*pointer)(void *context, enum tbw_pointer kind, double x, double y);
    /// Positive is up, in points.
    void (*scrolled)(void *context, double distance);
    /// `key` is a Windows virtual key code. Returns whether it was used.
    int (*key)(void *context, int key, int modifiers);
    void (*activated)(void *context, int is_active);
    /// The user asked to close it; the window stays until `tbw_window_destroy`.
    void (*close)(void *context);
    void (*scale_changed)(void *context);
    /// A screen reader, or another program that helps the user, acts on an element.
    void (*act)(void *context, int32_t element, enum tbw_action action);
};

tbw_window *tbw_window_create(
    enum tbw_window_kind kind, const char *title, tbw_window *owner, struct tbw_window_handler handler
);
/// Frees the last window's drawing libraries too.
void tbw_window_destroy(tbw_window *window);
/// The window as Windows knows it.
void *tbw_window_handle(tbw_window *window);
/// Pixels.
void tbw_window_move(tbw_window *window, tbw_rect frame);
/// Gives a framed window room for this much content; the first time in the middle of the screen.
void tbw_window_fit(tbw_window *window, double width, double height);
/// The most content a framed window has room for.
double tbw_window_available_height(tbw_window *window);
void tbw_window_show(tbw_window *window);
void tbw_window_set_title(tbw_window *window, const char *title);
void tbw_window_set_icon(tbw_window *window, const uint32_t *pixels, int size);
/// Turns the title bar and the tooltip light or dark.
void tbw_window_use_dark(tbw_window *window, int is_dark, tbw_color background);
void tbw_window_redraw(tbw_window *window);
int tbw_window_is_active(tbw_window *window);
/// Shown while the pointer rests in `rect`; NULL shows none.
void tbw_window_set_tip(tbw_window *window, const char *text, tbw_rect rect);
/// Draws the window into a bitmap file; for tests.
int tbw_window_save_picture(tbw_window *window, const char *path);

// MARK: - Screen readers

enum tbw_role {
    tbw_role_group, tbw_role_text, tbw_role_heading, tbw_role_button, tbw_role_toggle, tbw_role_picture
};
enum tbw_state {
    tbw_state_focusable = 1, tbw_state_disabled = 2, tbw_state_on = 4, tbw_state_opens_menu = 8, tbw_state_default = 16
};
struct tbw_element {
    /// Stays the same while the element stays. 0 is the window.
    int32_t identifier;
    int32_t parent;
    enum tbw_role role;
    int states;
    const char *name;
    const char *help;
    tbw_rect frame;
};
/// Replaces what the window says it holds. Parents come before their children.
void tbw_window_set_elements(tbw_window *window, const struct tbw_element *elements, size_t count);
/// 0 when nothing has the keyboard.
void tbw_window_set_focus(tbw_window *window, int32_t element);

// MARK: - Menus

typedef struct tbw_menu tbw_menu;
enum tbw_menu_flag { tbw_menu_checked = 1, tbw_menu_disabled = 2 };
tbw_menu *tbw_menu_create(void);
/// `identifier` is positive. `detail` stands at the other edge; NULL for none.
void tbw_menu_add_item(tbw_menu *menu, int identifier, const char *title, const char *detail, int flags);
void tbw_menu_add_separator(tbw_menu *menu);
/// The menu owns `submenu` from here on.
void tbw_menu_add_submenu(tbw_menu *menu, const char *title, const char *detail, tbw_menu *submenu);
/// Shows the menu, frees it, and returns what was chosen, or 0. Only from the loop, never from a task. With a window
/// `beside` is in its points and stays uncovered; without one it is in pixels, and the taskbar
/// stays uncovered.
int tbw_menu_show(tbw_menu *menu, tbw_window *window, tbw_rect beside);

// MARK: - The desktop

/// Returns 0 when the text is on the clipboard.
int tbw_copy_text(const char *text);
/// Opens an address or a folder in the program the user chose for it.
int tbw_open(const char *target);
/// Shows files selected in File Explorer. All of them are in the first one's folder.
int tbw_reveal(const char *const *paths, size_t count);
/// Asks for a folder, starting in `start`. Returns its path, to be freed, or NULL. Only from the loop, never from a
/// task.
char *tbw_choose_folder(tbw_window *owner, const char *title, const char *button, const char *start);
/// Ends the picker that is open, if one is.
void tbw_cancel_choosing(void);

/// A text value under HKEY_CURRENT_USER, to be freed; NULL when there is none.
char *tbw_registry_text(const char *key, const char *name);
/// NULL removes the value. Returns 0, or the system's error code.
int tbw_registry_set_text(const char *key, const char *name, const char *value);
/// Reads up to `capacity` bytes of a binary value. Returns its size, or -1.
int tbw_registry_bytes(const char *key, const char *name, uint8_t *buffer, int capacity);

// MARK: - Notifications

enum tbw_toast_permission { tbw_toast_allowed, tbw_toast_refused, tbw_toast_unavailable };
/// `argument` is empty for a click on the notification itself.
typedef void (*tbw_toast_handler)(void *context, const char *argument);
/// Names the app to Windows. Returns 0 when it can show notifications.
int tbw_toast_prepare(
    const char *identifier, const char *name, const char *icon, tbw_toast_handler handler, void *context
);
enum tbw_toast_permission tbw_toast_read_permission(void);
/// A later one with the same `tag` takes the earlier one's place. `button` may be NULL.
int tbw_toast_show(const char *tag, const char *title, const char *body, const char *button, const char *argument);

#ifdef __cplusplus
}
#endif

#endif

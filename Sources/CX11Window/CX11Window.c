#include "CX11Window.h"

#include <gtk/gtk.h>
#include <math.h>

void tb_x11_prefer(void) { gdk_set_allowed_backends("x11,*"); }

#ifdef GDK_WINDOWING_X11
#include <gdk/x11/gdkx.h>

// GTK 4.18 marks its X11 functions as deprecated and names nothing in their place; they work in all of GTK 4.
G_GNUC_BEGIN_IGNORE_DEPRECATIONS

static GdkDisplay *x11_display(void) {
    GdkDisplay *display = gdk_display_get_default();
    return display != NULL && GDK_IS_X11_DISPLAY(display) ? display : NULL;
}

static GdkSurface *x11_surface(void *window) {
    GdkSurface *surface = gtk_native_get_surface(GTK_NATIVE(window));
    return surface != NULL && GDK_IS_X11_SURFACE(surface) ? surface : NULL;
}

static TBArea area(GdkRectangle from) { return (TBArea){from.x, from.y, from.width, from.height}; }

bool tb_x11_is_used(void) { return x11_display() != NULL; }

bool tb_x11_find_screen(bool reads_pointer, TBScreen *found) {
    GdkDisplay *display = x11_display();
    if (display == NULL) return false;
    GListModel *monitors = gdk_display_get_monitors(display);
    guint count = g_list_model_get_n_items(monitors);
    if (count == 0) return false;

    Window root = gdk_x11_display_get_xrootwindow(display), ignored_window;
    int device_x = 0, device_y = 0, ignored;
    unsigned int ignored_mask;
    bool has_pointer = reads_pointer &&
        XQueryPointer(gdk_x11_display_get_xdisplay(display), root, &ignored_window, &ignored_window, &device_x, &device_y,
                      &ignored, &ignored, &ignored_mask);

    GdkMonitor *chosen = NULL;
    *found = (TBScreen){0};
    for (guint i = 0; has_pointer && chosen == NULL && i < count; i++) {
        // The model keeps every monitor alive.
        GdkMonitor *monitor = g_list_model_get_item(monitors, i);
        g_object_unref(monitor);
        int scale = gdk_monitor_get_scale_factor(monitor);
        GdkRectangle geometry;
        gdk_monitor_get_geometry(monitor, &geometry);
        if (!gdk_rectangle_contains_point(&geometry, device_x / scale, device_y / scale)) continue;
        chosen = monitor;
        found->has_pointer = true;
        found->pointer_x = device_x / scale;
        found->pointer_y = device_y / scale;
    }
    if (chosen == NULL) chosen = gdk_x11_display_get_primary_monitor(display);
    if (chosen == NULL) {
        chosen = g_list_model_get_item(monitors, 0);
        g_object_unref(chosen);
    }
    GdkRectangle geometry, free_area;
    gdk_monitor_get_geometry(chosen, &geometry);
    gdk_x11_monitor_get_workarea(chosen, &free_area);
    found->screen = area(geometry);
    found->free = area(free_area);
    return true;
}

void tb_x11_move(void *window, int x, int y) {
    GdkSurface *surface = x11_surface(window);
    if (surface == NULL) return;
    double shadow_x = 0, shadow_y = 0;
    gtk_native_get_surface_transform(GTK_NATIVE(window), &shadow_x, &shadow_y);
    int scale = gdk_surface_get_scale_factor(surface);
    Display *display = gdk_x11_display_get_xdisplay(gdk_surface_get_display(surface));
    Window id = gdk_x11_surface_get_xid(surface);

    // Else the window manager picks a place of its own when the window appears.
    XSizeHints *hints = XAllocSizeHints();
    if (hints != NULL) {
        long supplied = 0;
        XGetWMNormalHints(display, id, hints, &supplied);
        hints->flags |= USPosition;
        XSetWMNormalHints(display, id, hints);
        XFree(hints);
    }
    XMoveWindow(display, id, (int)lround((x - shadow_x) * scale), (int)lround((y - shadow_y) * scale));
    gdk_display_flush(gdk_surface_get_display(surface));
}

bool tb_x11_position(void *window, int *x, int *y) {
    GdkSurface *surface = x11_surface(window);
    if (surface == NULL) return false;
    GdkDisplay *display = gdk_surface_get_display(surface);
    double shadow_x = 0, shadow_y = 0;
    gtk_native_get_surface_transform(GTK_NATIVE(window), &shadow_x, &shadow_y);
    int scale = gdk_surface_get_scale_factor(surface), root_x = 0, root_y = 0;
    Window ignored;
    if (!XTranslateCoordinates(gdk_x11_display_get_xdisplay(display), gdk_x11_surface_get_xid(surface),
                               gdk_x11_display_get_xrootwindow(display), 0, 0, &root_x, &root_y, &ignored)) return false;
    *x = (int)lround((double)root_x / scale + shadow_x);
    *y = (int)lround((double)root_y / scale + shadow_y);
    return true;
}

void tb_x11_set_listed(void *window, bool is_listed) {
    GdkSurface *surface = x11_surface(window);
    if (surface == NULL) return;
    gdk_x11_surface_set_skip_taskbar_hint(surface, !is_listed);
    gdk_x11_surface_set_skip_pager_hint(surface, !is_listed);
}

G_GNUC_END_IGNORE_DEPRECATIONS

#else

bool tb_x11_is_used(void) { return false; }
bool tb_x11_find_screen(bool reads_pointer, TBScreen *found) { return false; }
void tb_x11_move(void *window, int x, int y) {}
bool tb_x11_position(void *window, int *x, int *y) { return false; }
void tb_x11_set_listed(void *window, bool is_listed) {}

#endif

#ifndef TOKENBOARD_CGTK_H
#define TOKENBOARD_CGTK_H

#include <fontconfig/fontconfig.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <glib-unix.h>
#include <gtk/gtk.h>

// GTK's casts are macros and some of its calls take a variable number of arguments; Swift sees neither. Everything
// else is called directly.

/// libdispatch's hooks for a foreign main loop, which Foundation's run loop uses too: a descriptor that becomes readable
/// when the main queue has work, and the call that does the work.
int _dispatch_get_main_queue_handle_4CF(void);
void _dispatch_main_queue_callback_4CF(void *message);

static inline void tb_connect(gpointer object, const char *signal, GCallback callback, gpointer data,
                              GClosureNotify release) {
    g_signal_connect_data(object, signal, callback, data, release, (GConnectFlags)0);
}

static inline void tb_set_accessible_label(GtkWidget *widget, const char *label) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL, label, -1);
}

static inline void tb_set_accessible_description(GtkWidget *widget, const char *text) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_DESCRIPTION, text, -1);
}

static inline void tb_hide_from_reader(GtkWidget *widget) {
    gtk_accessible_update_state(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_STATE_HIDDEN, TRUE, -1);
}

static inline void tb_set_pressed(GtkWidget *widget, gboolean pressed) {
    gtk_accessible_update_state(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_STATE_PRESSED,
                                pressed ? GTK_ACCESSIBLE_TRISTATE_TRUE : GTK_ACCESSIBLE_TRISTATE_FALSE, -1);
}

/// A drawing whose accessible label says what it shows.
static inline GtkWidget *tb_picture_new(void) {
    return GTK_WIDGET(g_object_new(GTK_TYPE_DRAWING_AREA, "accessible-role", GTK_ACCESSIBLE_ROLE_IMG, NULL));
}

/// A drawing a screen reader passes over.
static inline GtkWidget *tb_decoration_new(void) {
    return GTK_WIDGET(g_object_new(GTK_TYPE_DRAWING_AREA, "accessible-role", GTK_ACCESSIBLE_ROLE_PRESENTATION, NULL));
}

/// A box read as one thing, with its own label.
static inline GtkWidget *tb_group_new(GtkOrientation orientation, int spacing) {
    return GTK_WIDGET(g_object_new(GTK_TYPE_BOX, "accessible-role", GTK_ACCESSIBLE_ROLE_GROUP, "orientation", orientation,
                                   "spacing", spacing, NULL));
}

static inline GtkWidget *tb_heading_new(void) {
    return GTK_WIDGET(g_object_new(GTK_TYPE_LABEL, "accessible-role", GTK_ACCESSIBLE_ROLE_HEADING, NULL));
}

static inline GtkAlertDialog *tb_alert_new(const char *title, const char *message) {
    GtkAlertDialog *dialog = gtk_alert_dialog_new("%s", title);
    gtk_alert_dialog_set_detail(dialog, message);
    return dialog;
}

static inline void tb_prefer_dark(gboolean dark) {
    g_object_set(gtk_settings_get_default(), "gtk-application-prefer-dark-theme", dark, NULL);
}

/// For this program alone.
static inline void tb_add_font(const char *path) { FcConfigAppFontAddFile(NULL, (const FcChar8 *)path); }

/// The size of the desktop's font, which follows the user's choice of larger text.
static inline double tb_font_pixels(void) {
    char *name = NULL;
    int dpi = 0;
    g_object_get(gtk_settings_get_default(), "gtk-font-name", &name, "gtk-xft-dpi", &dpi, NULL);
    PangoFontDescription *font = pango_font_description_from_string(name ? name : "");
    double size = (double)pango_font_description_get_size(font) / PANGO_SCALE;
    // The setting is in 1024ths, and -1 where the desktop says nothing.
    if (!pango_font_description_get_size_is_absolute(font)) size *= (dpi > 0 ? dpi / 1024.0 : 96) / 72;
    pango_font_description_free(font);
    g_free(name);
    return size;
}

static inline GtkWidget *tb_widget(gpointer widget) { return GTK_WIDGET(widget); }
static inline GtkWindow *tb_window(GtkWidget *widget) { return GTK_WINDOW(widget); }
static inline GtkLabel *tb_label(GtkWidget *widget) { return GTK_LABEL(widget); }
static inline GtkBox *tb_box(GtkWidget *widget) { return GTK_BOX(widget); }
static inline GtkPopover *tb_popover(GtkWidget *widget) { return GTK_POPOVER(widget); }
static inline GtkWidget *tb_as_widget(void *widget) { return GTK_WIDGET(widget); }
static inline void tb_use_font(GtkSettings *settings, const char *name) { g_object_set(settings, "gtk-font-name", name, NULL); }
static inline GtkGrid *tb_grid(GtkWidget *widget) { return GTK_GRID(widget); }
static inline GtkButton *tb_button(GtkWidget *widget) { return GTK_BUTTON(widget); }
static inline GtkDrawingArea *tb_drawing_area(GtkWidget *widget) { return GTK_DRAWING_AREA(widget); }
static inline GtkMenuButton *tb_menu_button(GtkWidget *widget) { return GTK_MENU_BUTTON(widget); }
static inline GtkStack *tb_stack(GtkWidget *widget) { return GTK_STACK(widget); }
/// What a click ends in, without the quarter second a button first shows itself pressed.
static inline void tb_click(GtkWidget *button) { g_signal_emit_by_name(button, "clicked"); }
static inline GtkSwitch *tb_switch(GtkWidget *widget) { return GTK_SWITCH(widget); }
static inline GtkScrolledWindow *tb_scrolled(GtkWidget *widget) { return GTK_SCROLLED_WINDOW(widget); }
static inline GtkSpinner *tb_spinner(GtkWidget *widget) { return GTK_SPINNER(widget); }
static inline GtkAboutDialog *tb_about_dialog(GtkWidget *widget) { return GTK_ABOUT_DIALOG(widget); }
static inline GApplication *tb_application(GtkApplication *application) { return G_APPLICATION(application); }
static inline GActionGroup *tb_action_group(GSimpleActionGroup *group) { return G_ACTION_GROUP(group); }
static inline GActionMap *tb_action_map(gpointer map) { return G_ACTION_MAP(map); }
static inline GAction *tb_action(GSimpleAction *action) { return G_ACTION(action); }
static inline GMenuModel *tb_menu_model(GMenu *menu) { return G_MENU_MODEL(menu); }
static inline GtkStyleProvider *tb_style_provider(GtkCssProvider *provider) { return GTK_STYLE_PROVIDER(provider); }

#endif

#ifndef RUNNER_SCALE_WATCH_H_
#define RUNNER_SCALE_WATCH_H_

// Keeps the window usable when its scale changes, which happens when the
// monitor configuration changes: a monitor is plugged in or out, the lid is
// closed, the resolution or the scale is changed. GTK3 rounds a fractional
// scale (1.25) up, so with one such monitor the scale goes between 1 and 2.
// Flutter 3.50 and GTK3 both get this wrong:
//
// - Wayland: the Flutter embedder (FlViewRendererSubsurface) sets the buffer
//   scale of the subsurface it renders into once, when it creates it. Frames
//   of the new scale are then shown at the old one: twice too large (1 -> 2)
//   or in a quarter of the window (2 -> 1). The embedder makes a new
//   subsurface, of the current scale, when GTK gives the window a new surface,
//   which GTK does when the window is hidden and shown again; so that is done.
// - X11 (XWayland): mutter keeps the X window at its size in pixels, so the
//   window becomes twice as large (2 -> 1: larger than the screen, the UI is
//   huge and cut off) or half as large (1 -> 2), and GTK keeps believing in
//   the size it asked for. Mutter takes no resize request for such a window
//   (maximized, or larger than its monitor), so the window is hidden, given
//   back the size it had (the work area if maximized) and shown again. A
//   minimized window is fixed when it is restored: hiding and showing it
//   earlier would bring it back on its own.
//
// Both are done once the scale has stayed put for a moment, as a monitor
// change brings several updates in a row. Same file in every app's runner;
// remove it once Flutter and GTK handle scale changes themselves.

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

typedef struct {
  GtkWindow* window;
  // Scale the window was last mapped with: the Wayland subsurface has it.
  gint mapped_scale;
  // Size the window had, in logical pixels, while the scale was stable: a
  // configure event commits it after kScaleWatchSettleMs without a scale
  // change.
  gint width, height;
  gint pending_width, pending_height;
  guint settle_timeout;
  // Pending fix after a scale change.
  guint apply_timeout;
  // Wayland: the window was shown again and has to bring the Flutter view to
  // its new surface.
  gboolean reattach;
  // X11: the scale changed while the window was minimized; its size is fixed
  // when it is restored.
  gboolean restore_on_deiconify;
} ScaleWatch;

// A configure event this soon before a scale change is the window manager
// already reacting to the new monitor configuration: not a size to restore.
static const guint kScaleWatchSettleMs = 500;
// Time without further scale changes after which the fix is applied.
static const guint kScaleWatchApplyMs = 300;

static gboolean scale_watch_settle(gpointer user_data) {
  ScaleWatch* self = static_cast<ScaleWatch*>(user_data);
  self->settle_timeout = 0;
  self->width = self->pending_width;
  self->height = self->pending_height;
  return G_SOURCE_REMOVE;
}

static void scale_watch_queue_resize_all(GtkWidget* widget, gpointer) {
  gtk_widget_queue_resize(widget);
  if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), scale_watch_queue_resize_all,
                         nullptr);
  }
}

static gboolean scale_watch_configure_cb(GtkWidget* widget,
                                         GdkEventConfigure* event,
                                         ScaleWatch* self) {
  // The Flutter embedder moves to a new surface when its widget is allocated,
  // but GTK allocates and maps it before it makes the surface (in the first
  // configure), and does not allocate it again at the same size.
  if (self->reattach) {
    self->reattach = FALSE;
    scale_watch_queue_resize_all(widget, nullptr);
  }
  if (self->apply_timeout != 0) {
    return FALSE;
  }
  self->pending_width = event->width;
  self->pending_height = event->height;
  if (self->settle_timeout != 0) {
    g_source_remove(self->settle_timeout);
  }
  self->settle_timeout =
      g_timeout_add(kScaleWatchSettleMs, scale_watch_settle, self);
  return FALSE;
}

// X11: gives the window back its size, in logical pixels, as far as it fits
// on its monitor; a maximized window the size of the work area.
static void scale_watch_restore_size(ScaleWatch* self) {
  GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(self->window));
  if (window == nullptr || self->width <= 0 || self->height <= 0) {
    return;
  }
  // A window hidden to the tray is left alone: GTK gives it the size it
  // believes in when it is shown again. A minimized one is fixed when it is
  // restored (scale_watch_state_cb): hiding and showing it now would bring it
  // back.
  GdkWindowState state = gdk_window_get_state(window);
  if (!gtk_widget_get_mapped(GTK_WIDGET(self->window))) {
    return;
  }
  if (state & GDK_WINDOW_STATE_ICONIFIED) {
    self->restore_on_deiconify = TRUE;
    return;
  }
  gboolean maximized = (state & GDK_WINDOW_STATE_MAXIMIZED) != 0;
  gint width = self->width, height = self->height;
  GdkMonitor* monitor =
      gdk_display_get_monitor_at_window(gdk_window_get_display(window), window);
  if (monitor != nullptr) {
    GdkRectangle area;
    gdk_monitor_get_workarea(monitor, &area);
    width = maximized ? area.width : MIN(width, area.width);
    height = maximized ? area.height : MIN(height, area.height);
  }
  // GTK already believes in the size it asked for while the X server kept the
  // old one: compare with the server's.
  gint x, y, server_width, server_height;
  gdk_window_get_geometry(window, &x, &y, &server_width, &server_height);
  if (width == server_width && height == server_height) {
    return;
  }
  // The window manager keeps a size of its own for the window and does not
  // take requests that would change it: it does not resize a maximized
  // window, nor one larger than its monitor without a frame (it takes that
  // for a fullscreen one), and ignores a request for the size it believes the
  // window already has. A window shown again is placed anew, at the size it
  // has then; GTK keeps it maximized.
  gtk_widget_hide(GTK_WIDGET(self->window));
  gdk_window_resize(window, width, height);
  gtk_window_resize(self->window, width, height);
  gtk_widget_show(GTK_WIDGET(self->window));
  if (state & GDK_WINDOW_STATE_FOCUSED) {
    gtk_window_present(self->window);
  }
}

static gboolean scale_watch_apply(gpointer user_data) {
  ScaleWatch* self = static_cast<ScaleWatch*>(user_data);
  self->apply_timeout = 0;
  GtkWidget* window = GTK_WIDGET(self->window);

#ifdef GDK_WINDOWING_WAYLAND
  if (GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(window))) {
    // A hidden window gets a new surface, of the right scale, when it is shown.
    gint scale = gtk_widget_get_scale_factor(window);
    if (scale != self->mapped_scale && gtk_widget_get_mapped(window)) {
      gtk_widget_hide(window);
      self->reattach = TRUE;
      gtk_widget_show(window);
    }
    return G_SOURCE_REMOVE;
  }
#endif

  scale_watch_restore_size(self);
  return G_SOURCE_REMOVE;
}

static gboolean scale_watch_state_cb(GtkWidget*,
                                     GdkEventWindowState* event,
                                     ScaleWatch* self) {
  if (self->restore_on_deiconify &&
      (event->changed_mask & GDK_WINDOW_STATE_ICONIFIED) &&
      !(event->new_window_state & GDK_WINDOW_STATE_ICONIFIED)) {
    self->restore_on_deiconify = FALSE;
    if (self->apply_timeout != 0) {
      g_source_remove(self->apply_timeout);
    }
    self->apply_timeout =
        g_timeout_add(kScaleWatchApplyMs, scale_watch_apply, self);
  }
  return FALSE;
}

static void scale_watch_scale_cb(ScaleWatch* self) {
  // The size the window manager just gave is not one to restore.
  if (self->settle_timeout != 0) {
    g_source_remove(self->settle_timeout);
    self->settle_timeout = 0;
  }
  if (self->apply_timeout != 0) {
    g_source_remove(self->apply_timeout);
  }
  self->apply_timeout =
      g_timeout_add(kScaleWatchApplyMs, scale_watch_apply, self);
}

static void scale_watch_map_cb(ScaleWatch* self) {
  self->mapped_scale = gtk_widget_get_scale_factor(GTK_WIDGET(self->window));
}

static void scale_watch_free(gpointer user_data, GClosure*) {
  ScaleWatch* self = static_cast<ScaleWatch*>(user_data);
  if (self->settle_timeout != 0) {
    g_source_remove(self->settle_timeout);
  }
  if (self->apply_timeout != 0) {
    g_source_remove(self->apply_timeout);
  }
  g_free(self);
}

// Watches @window for as long as it lives.
static void scale_watch_attach(GtkWindow* window) {
  ScaleWatch* self = g_new0(ScaleWatch, 1);
  self->window = window;
  self->mapped_scale = gtk_widget_get_scale_factor(GTK_WIDGET(window));
  g_signal_connect_data(window, "notify::scale-factor",
                        G_CALLBACK(scale_watch_scale_cb), self,
                        scale_watch_free, G_CONNECT_SWAPPED);
  g_signal_connect_swapped(window, "map", G_CALLBACK(scale_watch_map_cb),
                           self);
  g_signal_connect(window, "configure-event",
                   G_CALLBACK(scale_watch_configure_cb), self);
  g_signal_connect(window, "window-state-event",
                   G_CALLBACK(scale_watch_state_cb), self);
}

#endif  // RUNNER_SCALE_WATCH_H_

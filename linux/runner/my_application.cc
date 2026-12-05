#include "my_application.h"

#include <EGL/egl.h>
#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* clipboard_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Answers the call that asked for the image on the clipboard, with the image
// as a PNG, or with null when the clipboard holds none.
static void clipboard_image_cb(GtkClipboard* clipboard, GdkPixbuf* pixbuf,
                               gpointer user_data) {
  g_autoptr(FlMethodCall) method_call = FL_METHOD_CALL(user_data);
  g_autoptr(FlValue) result = nullptr;
  gchar* buffer = nullptr;
  gsize size = 0;
  if (pixbuf != nullptr &&
      gdk_pixbuf_save_to_buffer(pixbuf, &buffer, &size, "png", nullptr,
                                nullptr)) {
    result = fl_value_new_uint8_list(reinterpret_cast<uint8_t*>(buffer), size);
    g_free(buffer);
  } else {
    result = fl_value_new_null();
  }
  fl_method_call_respond_success(method_call, result, nullptr);
}

// The channel "tncode/clipboard", for what Flutter's own clipboard does not
// give, which is anything but text. Its one method is "image".
static void clipboard_method_call_cb(FlMethodChannel* channel,
                                     FlMethodCall* method_call,
                                     gpointer user_data) {
  if (strcmp(fl_method_call_get_name(method_call), "image") == 0) {
    gtk_clipboard_request_image(gtk_clipboard_get(GDK_SELECTION_CLIPBOARD),
                                clipboard_image_cb, g_object_ref(method_call));
  } else {
    fl_method_call_respond_not_implemented(method_call, nullptr);
  }
}

// Finds the widget that Flutter draws the view with under Wayland. It is a
// child of the view that only the view knows of, hence gtk_container_forall.
static void find_renderer(GtkWidget* widget, gpointer found) {
  if (g_strcmp0(G_OBJECT_TYPE_NAME(widget), "FlViewRendererSubsurface") == 0) {
    *static_cast<GtkWidget**>(found) = widget;
  } else if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), find_renderer, found);
  }
}

// Called when the scale of the view changes, as it does when the window comes
// to a monitor of another scale.
//
// Flutter 3.50 draws into a Wayland subsurface whose buffer scale is set
// once, when the subsurface is made. GTK makes a window at the scale of a
// monitor it knows of, which need not be the one the window opens on, so on
// a monitor of a lower scale the page was drawn small in the top left corner
// (https://github.com/flutter/flutter/issues/196476). Realizing the renderer
// again has it make a new subsurface at the scale of now.
//
// The view starts the engine when the renderer is realized, so that is held
// back meanwhile. It also gives up the engine's OpenGL context there, which
// realizing can leave current on this thread, and that has to be done here
// in its place: the raster thread cannot take a context that is current on
// another thread, and the window would stay black.
//
// Under X11 there is no such renderer and this does nothing. Remove it once
// a release of Flutter has https://github.com/flutter/flutter/pull/197763.
static void view_scale_changed_cb(GObject* view, GParamSpec*, gpointer) {
  GtkWidget* renderer = nullptr;
  find_renderer(GTK_WIDGET(view), &renderer);
  if (renderer == nullptr || !gtk_widget_get_realized(renderer)) return;
  const GSignalMatchType match =
      static_cast<GSignalMatchType>(G_SIGNAL_MATCH_ID | G_SIGNAL_MATCH_DATA);
  const guint realize = g_signal_lookup("realize", GTK_TYPE_WIDGET);
  const gboolean mapped = gtk_widget_get_mapped(renderer);
  g_signal_handlers_block_matched(renderer, match, realize, 0, nullptr,
                                  nullptr, view);
  gtk_widget_unrealize(renderer);
  gtk_widget_realize(renderer);
  g_signal_handlers_unblock_matched(renderer, match, realize, 0, nullptr,
                                    nullptr, view);
  const EGLDisplay display = eglGetCurrentDisplay();
  if (display != EGL_NO_DISPLAY) {
    eglMakeCurrent(display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  }
  if (mapped) gtk_widget_map(renderer);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1540, 880);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "tncode");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  g_signal_connect(view, "notify::scale-factor",
                   G_CALLBACK(view_scale_changed_cb), nullptr);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->clipboard_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "tncode/clipboard", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->clipboard_channel, clipboard_method_call_cb, self, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->clipboard_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}

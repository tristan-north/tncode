#include "my_application.h"

int main(int argc, char** argv) {
  // Flutter 3.50 draws into a Wayland subsurface whose buffer scale is set
  // once, when the window is made. With monitors of different scales the
  // window is made at the highest scale, so on a monitor of a lower scale the
  // page is drawn small in the top left corner. The same path can deadlock
  // against GTK during a resize
  // (https://github.com/flutter/flutter/issues/196529). X11 does not take
  // that path, so prefer it where there is an X server, which under Wayland
  // means running through Xwayland. Remove this once Flutter has a fix.
  gdk_set_allowed_backends("x11,*");

  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}

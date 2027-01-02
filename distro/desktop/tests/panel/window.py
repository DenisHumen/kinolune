# SPDX-License-Identifier: MPL-2.0
"""A window that calls itself any program, with a colour or a picture in it: ID TITLE FILL (DSN-078).

With "file:///path" in place of FILL the window is a file that can be dragged away.
"""

import signal
import sys

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, GdkPixbuf, GLib, Gtk  # noqa: E402

ident, title, fill = sys.argv[1:4]
GLib.set_prgname(ident)
signal.signal(signal.SIGTERM, signal.SIG_DFL)
win = Gtk.Window(title=title)
win.set_default_size(900, 560)
area = Gtk.DrawingArea()
picture = None if fill.startswith(("#", "file:")) else GdkPixbuf.Pixbuf.new_from_file(fill)


def draw(widget, cr) -> None:
    w, h = widget.get_allocated_width(), widget.get_allocated_height()
    if picture:
        # Like "cover" of CSS: no empty edges.
        k = max(w / picture.get_width(), h / picture.get_height())
        cr.scale(k, k)
        Gdk.cairo_set_source_pixbuf(cr, picture, (w / k - picture.get_width()) / 2, (h / k - picture.get_height()) / 2)
    else:
        colour = Gdk.RGBA()
        colour.parse(fill if fill.startswith("#") else "#446688")
        Gdk.cairo_set_source_rgba(cr, colour)
    cr.paint()


area.connect("draw", draw)
if fill.startswith("file:"):
    area.add_events(Gdk.EventMask.BUTTON_PRESS_MASK)
    area.drag_source_set(Gdk.ModifierType.BUTTON1_MASK, [], Gdk.DragAction.COPY)
    area.drag_source_add_uri_targets()
    area.connect("drag-data-get", lambda _w, _c, data, *_: data.set_uris([fill]))
win.add(area)
win.connect("destroy", Gtk.main_quit)
win.show_all()
Gtk.main()

# SPDX-License-Identifier: MPL-2.0
# A stand-in for GNOME Shell notifications: logs Notify and "clicks" it.
import sys
from gi.repository import Gio, GLib
XML = """<node><interface name="org.freedesktop.Notifications">
<method name="Notify"><arg type="s" direction="in"/><arg type="u" direction="in"/><arg type="s" direction="in"/>
<arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="as" direction="in"/><arg type="a{sv}" direction="in"/>
<arg type="i" direction="in"/><arg type="u" direction="out"/></method>
<method name="GetCapabilities"><arg type="as" direction="out"/></method>
<signal name="ActionInvoked"><arg type="u"/><arg type="s"/></signal>
<signal name="NotificationClosed"><arg type="u"/><arg type="u"/></signal>
</interface></node>"""
node = Gio.DBusNodeInfo.new_for_xml(XML)
log = open("/out/notify.log", "a", buffering=1)
state = {"n": 0}
def call(conn, sender, path, iface, method, params, inv):
    if method == "GetCapabilities":
        inv.return_value(GLib.Variant("(as)", (["actions", "body"],))); return
    app, rid, icon, summary, body, actions, hints, exp = params.unpack()
    state["n"] += 1; nid = state["n"]
    log.write(f"Notify id={nid} summary={summary!r} body={body!r} actions={actions}\n")
    inv.return_value(GLib.Variant("(u)", (nid,)))
    def click():
        log.write(f"click id={nid}\n")
        conn.emit_signal(None, path, iface, "ActionInvoked", GLib.Variant("(us)", (nid, "default")))
        return False
    GLib.timeout_add(1500, click)
def acquired(conn, name):
    conn.register_object("/org/freedesktop/Notifications", node.interfaces[0], call, None, None)
Gio.bus_own_name(Gio.BusType.SESSION, "org.freedesktop.Notifications", 0, None, acquired, None)
GLib.MainLoop().run()

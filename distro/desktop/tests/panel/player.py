# SPDX-License-Identifier: MPL-2.0
"""A player that only says what it plays, as programs do over MPRIS (DSN-078).

NAME key=value ...: title, artist, album, art (a file), length and at in seconds, entry (desktop
file), paused, next, noseek, volume=none (cannot be changed, as in our app). What it is told goes to player.log.
"""

import sys
import time
from pathlib import Path

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

ROOT, PLAYER, PROPS = "org.mpris.MediaPlayer2", "org.mpris.MediaPlayer2.Player", "org.freedesktop.DBus.Properties"
name = sys.argv[1]
say = dict(a.partition("=")[::2] for a in sys.argv[2:])
started, at = time.monotonic(), float(say.get("at", 0)) * 1e6


class Player(dbus.service.Object):
    playing = "paused" not in say
    volume = 1.0

    def position(self) -> dbus.Int64:
        return dbus.Int64(at + (time.monotonic() - started) * 1e6 * self.playing)

    def log(self, *what) -> None:
        with Path("/out/player.log").open("a") as file:
            print(name, *what, file=file)

    def turn(self, playing: bool) -> None:
        global at, started
        at, started, self.playing = float(self.position()), time.monotonic(), playing
        self.PropertiesChanged(PLAYER, {"PlaybackStatus": "Playing" if playing else "Paused"}, [])

    @dbus.service.method(PROPS, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        if interface == ROOT:
            return {"Identity": say.get("identity", name), "DesktopEntry": say.get("entry", ""), "CanRaise": False, "CanQuit": False}
        meta = {"mpris:trackid": dbus.ObjectPath("/track/1"), "xesam:title": say.get("title", ""), "mpris:length": dbus.Int64(float(say.get("length", 0)) * 1e6)}
        meta |= {"xesam:artist": dbus.Array([say["artist"]] if "artist" in say else [], "s")}
        meta |= {"xesam:album": say["album"]} if "album" in say else {}
        meta |= {"mpris:artUrl": "file://" + say["art"]} if "art" in say else {}
        return {
            "PlaybackStatus": "Playing" if self.playing else "Paused", "Metadata": dbus.Dictionary(meta, signature="sv"), "Position": self.position(),
            "Rate": 1.0, "Volume": self.volume, "CanControl": True, "CanPlay": True, "CanPause": True, "CanSeek": "noseek" not in say,
            "CanGoNext": "next" in say, "CanGoPrevious": "next" in say,
        }  # fmt: skip

    @dbus.service.method(PROPS, in_signature="ss", out_signature="v")
    def Get(self, interface, key):
        return self.GetAll(interface)[key]

    @dbus.service.method(PROPS, in_signature="ssv")
    def Set(self, interface, key, value):
        self.log("set", key, value)
        if key == "Volume" and say.get("volume") == "none":
            raise dbus.exceptions.DBusException("read only", name="org.freedesktop.DBus.Error.PropertyReadOnly")
        self.volume = float(value)
        self.PropertiesChanged(PLAYER, {"Volume": self.volume}, [])

    @dbus.service.signal(PROPS, signature="sa{sv}as")
    def PropertiesChanged(self, interface, changed, gone):
        pass

    @dbus.service.signal(PLAYER, signature="x")
    def Seeked(self, position):
        pass

    def to(self, where: float) -> None:
        global at, started
        at, started = max(0.0, where), time.monotonic()
        self.Seeked(dbus.Int64(at))

    @dbus.service.method(PLAYER, in_signature="x")
    def Seek(self, by):
        self.log("seek", by // 1000000)
        self.to(float(self.position()) + by)

    @dbus.service.method(PLAYER, in_signature="ox")
    def SetPosition(self, track, where):
        self.log("position", where // 1000000)
        self.to(where)

    @dbus.service.method(PLAYER)
    def PlayPause(self):
        self.log("playpause")
        self.turn(not self.playing)

    @dbus.service.method(PLAYER)
    def Play(self):
        self.log("play")
        self.turn(True)

    @dbus.service.method(PLAYER)
    def Pause(self):
        self.log("pause")
        self.turn(False)

    @dbus.service.method(PLAYER)
    def Next(self):
        self.log("next")

    @dbus.service.method(PLAYER)
    def Previous(self):
        self.log("previous")


dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SessionBus()
owner = dbus.service.BusName(f"{ROOT}.{name}", bus)
Player(bus, "/org/mpris/MediaPlayer2")
GLib.MainLoop().run()

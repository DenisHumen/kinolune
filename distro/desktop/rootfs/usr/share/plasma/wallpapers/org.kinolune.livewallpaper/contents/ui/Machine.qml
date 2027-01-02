// SPDX-License-Identifier: MPL-2.0
// What the whole computer says about moving: one of these for all screens.
pragma Singleton
import QtQuick
import org.kde.kirigami as Kirigami
import org.kde.plasma.workspace.dbus as DBus

QtObject {
    id: machine

    // Why nothing moves on any screen, "" when nothing is against it.
    readonly property string rest: lessMotion ? "motion" : battery ? "battery" : saving ? "saving" : locked ? "locked" : ""

    // "Animation speed: instant" of System Settings.
    readonly property bool lessMotion: Kirigami.Units.longDuration <= 1
    readonly property bool battery: power.properties.OnBattery === true
    readonly property bool saving: profiles.properties.ActiveProfile === "power-saver"
    property bool locked: false
    // Windows are aside and the desktop is shown ("Peek at Desktop").
    property bool peek: false
    // The processor draws the desktop; unknown until KWin has answered.
    property bool noCard: false
    property bool asked: false

    // Our C++ part, null without it.
    readonly property var helper: helperLoader.item
    readonly property var hardware: helper?.hardware ?? null
    // Names of the screens that are off.
    readonly property var off: helper?.power.off ?? []

    readonly property LoggingCategory log: LoggingCategory {
        name: "kinolune.livewallpaper"
        defaultLogLevel: LoggingCategory.Warning
    }

    readonly property Loader helperLoader: Loader {
        source: "Helper.qml"
    }

    readonly property DBus.Properties power: DBus.Properties {
        busType: DBus.BusType.System
        service: "org.freedesktop.UPower"
        path: "/org/freedesktop/UPower"
        iface: "org.freedesktop.UPower"
    }

    readonly property DBus.Properties profiles: DBus.Properties {
        busType: DBus.BusType.System
        service: "org.freedesktop.UPower.PowerProfiles"
        path: "/org/freedesktop/UPower/PowerProfiles"
        iface: "org.freedesktop.UPower.PowerProfiles"
    }

    readonly property DBus.SignalWatcher lockWatcher: DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: "org.freedesktop.ScreenSaver"
        path: "/ScreenSaver"
        iface: "org.freedesktop.ScreenSaver"

        function dbusActiveChanged(active: bool): void {
            machine.locked = active;
        }
    }

    readonly property DBus.SignalWatcher peekWatcher: DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: "org.kde.KWin"
        path: "/KWin"
        iface: "org.kde.KWin"

        function dbusshowingDesktopChanged(showing: bool): void {
            machine.peek = showing;
        }
    }

    function ask(service: string, path: string, iface: string, member: string, answer: var): void {
        const reply = DBus.SessionBus.asyncCall({
            service: service,
            path: path,
            iface: iface,
            member: member,
            arguments: [],
            signature: ""
        });
        reply.finished.connect(() => {
            answer(reply.isError ? undefined : reply.value);
            reply.destroy();
        });
    }

    Component.onCompleted: {
        ask("org.freedesktop.ScreenSaver", "/ScreenSaver", "org.freedesktop.ScreenSaver", "GetActive", value => locked = value === true);
        ask("org.kde.KWin", "/KWin", "org.kde.KWin", "supportInformation", value => {
            noCard = /^(OpenGL renderer string|Compositing Type).*(llvmpipe|softpipe|swrast|SwiftShader|QPainter)/mi.test(value ?? "");
            asked = true;
            console.debug(log, "no graphics card:", noCard, "AV1:", hardware?.av1, "VP9:", hardware?.vp9, "C++ part:", helper !== null);
        });
    }
}

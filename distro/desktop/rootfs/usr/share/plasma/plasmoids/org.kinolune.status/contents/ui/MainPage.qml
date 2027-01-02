// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts
import QtQml

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// The first page of the popup.
ColumnLayout {
    id: page

    required property var host
    readonly property var backends: host.backends
    readonly property var sound: backends.sound
    readonly property var network: backends.network
    readonly property var blue: backends.bluetooth
    readonly property var screen: backends.screen
    readonly property var notices: backends.notices
    readonly property var tray: backends.tray
    readonly property var power: backends.power
    function say(key, ...values) { return host.say(key, ...values); }

    // With less height than all of it the programs go under one line.
    readonly property real whole: implicitHeight - (folded.visible ? folded.implicitHeight : 0) + (folded.visible ? (tray?.count ?? 0) * 40 : 0)
    property bool narrow: false
    onWholeChanged: Qt.callLater(() => narrow = whole > host.most || (tray?.count ?? 0) > 5)

    spacing: 0

    component Head: RowLayout {
        id: head
        property string title
        property string where
        property string to
        Layout.fillWidth: true
        Layout.bottomMargin: 6
        spacing: 8
        PanelText { Layout.fillWidth: true; text: head.title; Layout.minimumWidth: implicitWidth }
        Press {
            Layout.preferredHeight: 24
            Layout.preferredWidth: Math.min(240, Math.ceil(words.implicitWidth) + 32)
            Layout.rightMargin: -6
            radius: 8
            grow: 4
            visible: head.to !== ""
            name: page.say("more", head.title)
            description: head.where
            onActivated: page.host.go(head.to)
            PanelText {
                id: words
                anchors.right: parent.right
                anchors.rightMargin: 24
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, 208)
                role: "second"
                text: head.where
            }
            Glyph {
                anchors.right: parent.right
                anchors.rightMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                name: "chevron-right"
                size: 16
                color: Look.second(Kirigami.Theme.textColor)
            }
        }
    }
    component Line: Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: 1
        color: Qt.alpha(Kirigami.Theme.textColor, 0.10)
    }

    // 1. The home server
    Tile {
        Layout.fillWidth: true
        Layout.bottomMargin: 16
        visible: page.backends.server?.here ?? false
        sign: "cast"
        title: page.say("server")
        line: page.host.applet.people || page.say("nobody")
        on: (page.backends.server?.watching ?? 0) > 0
        switches: false
        arrow: true
        onActivated: { page.backends.server.open(); page.host.close(); }
    }

    // 2. Sound and brightness
    Head {
        visible: page.sound?.present ?? false
        title: page.say("sound")
        where: page.sound?.device ?? ""
        to: "Sound"
    }
    Bar {
        Layout.fillWidth: true
        Layout.bottomMargin: 16
        visible: page.sound?.present ?? false
        name: page.say("sound")
        sign: page.sound?.muted ? "volume-mute" : "volume"
        signName: page.say(page.sound?.muted ? "unmute" : "mute")
        value: page.sound?.percent ?? 0
        maximumValue: page.sound?.most ?? 100
        dimmed: page.sound?.muted ?? false
        onMoved: value => page.sound.set(value)
        onReleased: page.sound.click()
        onSignPressed: page.sound.mute()
    }
    Head {
        visible: page.screen?.present ?? false
        title: page.say("brightness")
        where: page.screen?.screens.objectAt(0)?.label ?? ""
        to: "Screen"
    }
    Bar {
        readonly property var display: page.screen?.screens.objectAt(0) ?? null
        Layout.fillWidth: true
        Layout.bottomMargin: 16
        visible: (page.screen?.present ?? false) && display !== null
        name: page.say("brightness")
        sign: "brightness"
        value: display?.percent ?? 0
        onMoved: value => display.set(value)
    }

    // 3. Switches with lists behind them
    GridLayout {
        Layout.fillWidth: true
        Layout.bottomMargin: 16
        columns: 2
        rowSpacing: 8
        columnSpacing: 8
        uniformCellWidths: true

        Tile {
            Layout.fillWidth: true
            visible: page.network !== null
            sign: page.network?.wifi || (page.network?.hasWifi && !page.network?.wired) ? "wifi" : "wired"
            title: page.say("network")
            line: {
                const n = page.network;
                if (!n) return "";
                if (n.flight) return page.say("flight");
                if (n.connecting) return page.say("connecting");
                if (n.limited) return page.say("limited");
                if (n.wired) return [page.say("cable"), page.speed(speed.item?.speed ?? 0)].filter(t => t !== "").join(", ");
                if (n.wifi) return n.ssid;
                return page.say("noNetwork");
            }
            on: page.network !== null && (page.network.wired || page.network.wifi || page.network.connecting)
            onActivated: page.host.go("Network")
            onSwitched: page.network.toggle()
        }
        Tile {
            Layout.fillWidth: true
            visible: page.blue?.present ?? false
            sign: "bluetooth"
            title: page.say("bluetooth")
            line: !page.blue?.on ? page.say("off") : page.blue.connected.length ? page.blue.connected.join(", ") : page.say("noDevices")
            on: page.blue?.on ?? false
            onActivated: page.host.go("Bluetooth")
            onSwitched: page.blue.toggle()
        }
        Tile {
            Layout.fillWidth: true
            visible: page.screen?.nightPresent ?? false
            sign: "night"
            title: page.say("night")
            line: {
                const s = page.screen;
                if (!s?.nightSet) return page.say("off");
                if (s.nightHeld) return page.say("nightHeld");
                if (s.nightAlways) return page.say("on");
                return isNaN(s.nightNext.getTime()) ? "" : page.say(s.nightNow ? "nightUntil" : "nightFrom", page.host.time(s.nightNext));
            }
            on: (page.screen?.nightNow ?? false) && !(page.screen?.nightHeld ?? false)
            // Without a timetable there is nothing to turn on: the page leads to it.
            onActivated: page.host.go("Night")
            onSwitched: page.screen.nightSet ? page.screen.holdNight() : page.host.go("Night")
        }
        Tile {
            Layout.fillWidth: true
            visible: page.notices !== null
            sign: "dnd"
            title: page.say("quiet")
            line: {
                const n = page.notices;
                return !n?.quiet ? page.say("off") : n.asked && !n.open ? page.say("nightUntil", page.host.time(n.until)) : page.say("on");
            }
            on: page.notices?.quiet ?? false
            onActivated: page.host.go("Quiet")
            onSwitched: page.notices.toggle()
        }
    }
    // The speed of the cable is asked only for an open popup.
    function speed(mbit) { return mbit >= 1000 ? say("gigabits", (mbit / 1000).toLocaleString(Qt.locale(), "f", mbit % 1000 ? 1 : 0)) : mbit > 0 ? say("megabits", mbit) : ""; }
    Loader {
        id: speed
        visible: false
        active: cable.path !== ""
        sourceComponent: page.network?.cable ?? null
        onLoaded: item.path = cable.path
    }
    Instantiator {
        id: cable
        property string path: ""
        model: page.network?.wired && page.host.applet.expanded ? nets.item : null
        QtObject {
            required property var model
            readonly property bool it: page.network !== null && page.network.isWired(model) && page.network.active(model)
            onItChanged: if (it) cable.path = model.DevicePath
            Component.onCompleted: if (it) cable.path = model.DevicePath
        }
    }
    Loader { id: nets; visible: false; active: page.network?.wired ?? false; sourceComponent: page.network?.networks ?? null }

    // 4. Programs of other people
    Line { visible: rows.visible || folded.visible }
    ColumnLayout {
        id: rows
        Layout.fillWidth: true
        visible: !page.narrow && (page.tray?.count ?? 0) > 0
        spacing: 0
        PanelText {
            Layout.topMargin: 12
            Layout.leftMargin: 4
            Layout.bottomMargin: 4
            role: "second"
            font.weight: Font.DemiBold
            text: page.say("background")
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }
        // The plates of the rows hang over the edge that the names stand on.
        TrayRows { Layout.fillWidth: true; Layout.leftMargin: -4; Layout.rightMargin: -4; host: page.host }
        Item { Layout.preferredHeight: 8 }
    }
    Press {
        id: folded
        Layout.fillWidth: true
        Layout.topMargin: 8
        Layout.bottomMargin: 8
        implicitHeight: 40
        visible: page.narrow && (page.tray?.count ?? 0) > 0
        name: page.say("background")
        description: page.tray?.count ?? ""
        onActivated: page.host.go("Tray")
        PanelText {
            anchors.left: parent.left
            anchors.leftMargin: 4
            anchors.verticalCenter: parent.verticalCenter
            role: "second"
            font.weight: Font.DemiBold
            text: page.say("background")
        }
        Row {
            anchors.right: parent.right
            anchors.rightMargin: 28
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            Repeater {
                model: page.narrow ? page.tray?.rows ?? null : null
                Kirigami.Icon {
                    required property var model
                    required property int index
                    visible: index < 5
                    width: 20
                    height: 20
                    source: page.tray.picture(model)
                }
            }
        }
        Glyph { anchors.right: parent.right; anchors.rightMargin: 4; anchors.verticalCenter: parent.verticalCenter; name: "chevron-right"; size: 16 }
    }

    // 5. Power and the way out
    Line { visible: foot.visible; Layout.bottomMargin: 12 }
    RowLayout {
        id: foot
        Layout.fillWidth: true
        Layout.rightMargin: -8 // the signs stand on the edge, their plates hang over
        visible: page.backends.session !== null
        spacing: 0
        Press {
            id: profile
            readonly property bool real: (page.power?.profiles.length ?? 0) > 0
            Layout.preferredHeight: 36
            Layout.preferredWidth: Math.ceil(profileWord.implicitWidth) + 40
            Layout.leftMargin: -4
            visible: real || (page.power?.battery ?? false)
            radius: 8
            grow: 4
            name: profileWord.text
            onActivated: page.host.go("Power")
            Glyph { x: 8; anchors.verticalCenter: parent.verticalCenter; name: "speed"; size: 18 }
            PanelText {
                id: profileWord
                x: 34
                anchors.verticalCenter: parent.verticalCenter
                font.weight: Font.Medium
                text: profile.real ? page.say("power", page.say(page.power.profile || "balanced")) : page.say("powerTitle")
            }
        }
        Item { Layout.fillWidth: true }
        component Exit: Press {
            id: way
            property string sign
            Layout.preferredWidth: 36
            Layout.preferredHeight: 36
            radius: 8
            grow: 4
            Glyph { anchors.centerIn: parent; name: way.sign; size: 20 }
        }
        Exit { sign: "settings"; name: page.say("settings"); onActivated: page.host.settings("") }
        Exit { sign: "sleep"; name: page.say("sleep"); visible: page.backends.session?.sleeps ?? false; onActivated: { page.host.close(); page.backends.session.sleep(); } }
        Exit { sign: "power"; name: page.say("shutDown"); visible: page.backends.session?.shuts ?? false; onActivated: { page.host.close(); page.backends.session.shutDown(); } }
    }
}

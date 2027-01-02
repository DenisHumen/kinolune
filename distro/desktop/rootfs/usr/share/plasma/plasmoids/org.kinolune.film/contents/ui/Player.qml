// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// The player over the slot: the picture, where the film is and when it ends, and its buttons.
// Seconds are counted here only, and only while it is open.
PopupFrame {
    id: frame

    readonly property bool music: root.mode === "music"
    readonly property var media: root.media
    readonly property real length: media?.length ?? 0
    property int second: 0
    readonly property real at: { second; root.at; return root.playing ? media.now() : 0; }
    readonly property real shown: line.held >= 0 ? line.held * length : at

    block: root.block
    contentWidth: 368
    spacing: 0

    function clock(time) {
        const all = Math.max(0, Math.round(time / 1e6)), hours = Math.floor(all / 3600), two = n => String(n).padStart(2, "0");
        return (hours ? hours + ":" + two(Math.floor(all / 60) % 60) : Math.floor(all / 60)) + ":" + two(all % 60);
    }

    Timer {
        running: root.expanded && root.playing && frame.media.playing
        interval: 1000
        repeat: true
        onTriggered: frame.second++
    }
    Loader {
        id: windows
        active: root.expanded && root.playing
        source: "BackendWindow.qml"
        Binding {
            target: windows.item
            property: "entry"
            value: root.player?.desktopEntry ?? ""
            when: windows.item !== null
        }
    }
    Keys.onPressed: event => {
        const act = { [Qt.Key_Space]: () => root.turn(), [Qt.Key_Left]: () => root.jump(-10), [Qt.Key_Right]: () => root.jump(10) }[event.key];
        if (act) {
            act();
            event.accepted = true;
        }
    }

    Picture {
        visible: !frame.music
        Layout.fillWidth: true
        Layout.preferredHeight: 207
        Layout.bottomMargin: 12
        radius: Look.innerRadius
        source: root.picture
        signSize: 48
    }
    RowLayout {
        Layout.fillWidth: true
        spacing: 12

        Picture {
            visible: frame.music
            Layout.preferredWidth: 96
            Layout.preferredHeight: 96
            radius: Look.innerRadius
            source: root.picture
            sign: "music"
            signSize: 32
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 0
            PanelText {
                Layout.fillWidth: true
                role: "heading"
                text: root.title
                maximumLineCount: 2
                wrapMode: frame.music ? Text.Wrap : Text.NoWrap
            }
            PanelText {
                Layout.fillWidth: true
                role: "second"
                visible: text !== ""
                text: {
                    if (!root.playing) {
                        return "";
                    }
                    if (frame.music) {
                        return root.player.artist;
                    }
                    const left = frame.length - frame.at;
                    const end = !frame.media.playing ? root.say("paused")
                        : frame.length > 0 ? root.say("ends", new Date(Date.now() + left / 1000 / (root.player.rate || 1)).toLocaleTimeString(Qt.locale(), Locale.ShortFormat)) : "";
                    return [root.player.artist, end].filter(Boolean).join(" · ");
                }
            }
            PanelText {
                Layout.fillWidth: true
                role: "second"
                visible: frame.music && text !== "" && text !== root.title
                text: root.player?.album ?? ""
            }
        }
        Round {
            visible: !frame.music && ((windows.item?.row ?? -1) >= 0 || (root.player?.canSetFullscreen ?? false))
            sign: "fullscreen"
            signSize: 20
            name: root.say("full")
            onActivated: {
                root.player.canSetFullscreen ? root.player.fullscreen = true : windows.item.fill();
                root.expanded = false; // last: with the popup goes what knows the window
            }
        }
    }

    // The line: 4 high, the press area 44.
    MouseArea {
        id: line
        property real held: -1 // the place of the handle while it is dragged
        readonly property real part: held >= 0 ? held : frame.length > 0 ? frame.at / frame.length : 0
        readonly property bool can: (root.player?.canSeek ?? false) && frame.length > 0

        Layout.fillWidth: true
        Layout.preferredHeight: 44
        Layout.topMargin: frame.music ? 0 : -6
        visible: frame.length > 0
        enabled: can
        hoverEnabled: true
        preventStealing: true
        activeFocusOnTab: can
        function place(mouse) { return Math.max(0, Math.min(1, (mouse.x - 7) / (width - 14))); }
        onPressed: mouse => held = place(mouse)
        onPositionChanged: mouse => { if (pressed) held = place(mouse); }
        onReleased: {
            root.player.position = Math.round(held * frame.length);
            settle.restart();
        }
        onCanceled: held = -1
        Timer {
            // The program answers a moment later; the handle does not jump back before that.
            id: settle
            interval: 300
            onTriggered: { line.held = -1; frame.media.ask(); }
        }
        Keys.onLeftPressed: root.jump(-10)
        Keys.onRightPressed: root.jump(10)
        Accessible.role: Accessible.Slider
        Accessible.name: root.say("position") + ", " + frame.clock(frame.shown)
        Accessible.focusable: true
        Accessible.onIncreaseAction: root.jump(10)
        Accessible.onDecreaseAction: root.jump(-10)

        Rectangle {
            id: track
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width
            height: 4
            radius: 2
            color: Qt.alpha(Kirigami.Theme.textColor, Look.track)
            Rectangle {
                width: handle.x + 7
                height: 4
                radius: 2
                color: Kirigami.Theme.textColor
            }
        }
        Rectangle {
            id: handle
            x: line.part * (parent.width - 14)
            anchors.verticalCenter: parent.verticalCenter
            width: 14
            height: 14
            radius: 7
            visible: line.can
            color: Kirigami.Theme.textColor
            Rectangle {
                anchors.fill: parent
                anchors.margins: -3
                radius: 10
                visible: line.activeFocus
                color: "transparent"
                border.width: 2
                border.color: Kirigami.Theme.textColor
            }
        }
    }
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: -12
        visible: line.visible
        PanelText {
            Layout.fillWidth: true
            role: "second"
            text: frame.clock(frame.shown)
        }
        PanelText {
            role: "second"
            text: "−" + frame.clock(frame.length - frame.shown)
        }
    }
    Row {
        Layout.alignment: Qt.AlignHCenter
        Layout.topMargin: 4
        spacing: 12

        readonly property bool sides: (root.player?.canGoPrevious ?? false) || (root.player?.canGoNext ?? false)
        Round {
            anchors.verticalCenter: parent.verticalCenter
            visible: parent.sides
            enabled: root.player?.canGoPrevious ?? false
            sign: "previous"
            filled: true
            name: root.say("previous")
            onActivated: root.player.Previous()
        }
        Round {
            anchors.verticalCenter: parent.verticalCenter
            visible: !frame.music
            enabled: root.player?.canSeek ?? false
            sign: "back10"
            name: root.say("back")
            onActivated: root.jump(-10)
        }
        Round {
            ring: true
            size: 52
            signSize: 24
            focus: true
            sign: root.playing && frame.media.playing ? "pause" : "play"
            progress: frame.length > 0 ? frame.shown / frame.length : 0
            name: root.say(root.playing && frame.media.playing ? "pause" : "resume")
            onActivated: root.turn()
        }
        Round {
            anchors.verticalCenter: parent.verticalCenter
            visible: !frame.music
            enabled: root.player?.canSeek ?? false
            sign: "fwd10"
            name: root.say("forward")
            onActivated: root.jump(10)
        }
        Round {
            anchors.verticalCenter: parent.verticalCenter
            visible: parent.sides
            enabled: root.player?.canGoNext ?? false
            sign: "next"
            filled: true
            name: root.say("next")
            onActivated: root.player.Next()
        }
    }
}

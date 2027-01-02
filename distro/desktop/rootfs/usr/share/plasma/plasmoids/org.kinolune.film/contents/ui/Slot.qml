// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// The slot in the panel: picture, two lines, and the ring that is both button and progress.
Cell {
    id: slot

    readonly property bool library: root.mode === "library" || root.mode === "empty"
    readonly property bool text: root.block.level < 2
    readonly property bool square: root.mode === "music" || library

    radius: root.block.cellRadius
    well.raised: root.block.wells
    well.open: root.expanded
    acceptedButtons: Qt.LeftButton | Qt.MiddleButton
    name: root.title
    description: root.second

    onActivated: root.act()
    onClicked: mouse => { if (mouse.button === Qt.MiddleButton && root.playing && root.media.playing) root.turn(); }
    onWheel: wheel => {
        // A touchpad sends many small steps.
        turned += wheel.angleDelta.y || wheel.angleDelta.x;
        const steps = Math.trunc(turned / 120);
        if (steps !== 0) {
            turned -= steps * 120;
            root.louder(steps * 0.05);
        }
    }
    property real turned: 0

    // A new film is told once, its minutes are not.
    readonly property string now: root.playing ? [root.title, root.mode === "music" ? root.second : ""].filter(Boolean).join(", ") : ""
    onNowChanged: if (now !== "") Accessible.announce(now, Accessible.Polite)

    Item {
        width: slot.width
        height: parent.height

        Picture {
            id: picture
            x: 6
            y: 6
            width: slot.square ? 36 : 64
            height: 36
            visible: !slot.library
            radius: Math.min(height / 2, root.block.pictureRadius)
            source: root.picture
            sign: root.mode === "music" ? "music" : "movie"
        }
        Rectangle {
            x: 6
            y: 6
            width: 36
            height: 36
            visible: slot.library
            radius: picture.radius
            color: Qt.alpha(Kirigami.Theme.textColor, 0.12)
            Glyph {
                anchors.centerIn: parent
                name: root.mode === "empty" ? "add" : "library"
                size: 20
            }
        }
        Column {
            x: 6 + picture.width + 10
            width: slot.library ? 168 : 132
            anchors.verticalCenter: parent.verticalCenter
            visible: slot.text
            PanelText {
                width: parent.width
                text: root.title
            }
            PanelText {
                width: parent.width
                role: "second"
                text: root.told || root.second
                color: root.expanded || slot.pressed ? Kirigami.Theme.textColor : Look.second(Kirigami.Theme.textColor)
            }
        }
        Row {
            anchors.right: parent.right
            anchors.rightMargin: 6
            y: 6
            spacing: 2
            visible: !slot.library

            Round {
                visible: root.playing && root.block.level === 0
                enabled: root.mode === "music" ? root.player?.canGoPrevious ?? false : root.player?.canSeek ?? false
                sign: root.mode === "music" ? "previous" : "back10"
                filled: root.mode === "music"
                signSize: root.mode === "music" ? 20 : 24
                name: root.say(root.mode === "music" ? "previous" : "back")
                onActivated: root.mode === "music" ? root.player.Previous() : root.jump(-10)
            }
            Round {
                ring: true
                sign: root.playing && root.media.playing ? "pause" : "play"
                signSize: 18
                progress: root.part
                name: [root.say(root.playing ? (root.media.playing ? "pause" : "resume") : "play"), root.title, root.mode === "music" ? "" : root.second].filter(Boolean).join(", ")
                onActivated: root.turn()
            }
            Round {
                visible: root.playing && root.block.level === 0
                enabled: root.mode === "music" ? root.player?.canGoNext ?? false : root.player?.canSeek ?? false
                sign: root.mode === "music" ? "next" : "fwd10"
                filled: root.mode === "music"
                signSize: root.mode === "music" ? 20 : 24
                name: root.say(root.mode === "music" ? "next" : "forward")
                onActivated: root.mode === "music" ? root.player.Next() : root.jump(10)
            }
        }
    }
}

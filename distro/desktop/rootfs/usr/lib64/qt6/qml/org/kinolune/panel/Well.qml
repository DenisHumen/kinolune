// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// The plate under anything that can be pressed: a step of the colour of the text for every state,
// and a ring outside of it for the keyboard.
Rectangle {
    id: well

    property bool raised: false // has a plate at rest (film slot, TV mode)
    property bool inUse: false // the program that is worked in
    // Its popup is open. Plasma itself puts a plate behind such an applet, in our style 16 %
    // (theme/plasma_style.py, tabbar), so this one steps back.
    property bool open: false
    // A popup of ours is open that Plasma does not know of (the windows of a program).
    property bool lit: false
    property bool hovered: false
    property bool pressed: false
    property bool focused: false
    property bool filled: false // silver instead of a plate (TV mode under the pointer)

    readonly property real part: pressed ? Look.pressed
        : open ? 0
        : lit ? Look.open
        : inUse ? Look.inUse(Kirigami.Theme.textColor) + (hovered ? 0.04 : 0)
        : hovered ? (raised ? 0.14 : Look.hover)
        : raised ? Look.rest : 0

    radius: Look.cellRadius
    color: filled ? Kirigami.Theme.textColor : Qt.alpha(Kirigami.Theme.textColor, part)

    Behavior on color {
        // Zero with "less motion": Kirigami scales its durations by the setting of the person.
        ColorAnimation { duration: Kirigami.Units.shortDuration > 0 ? Look.plateTime : 0 }
    }

    Rectangle {
        anchors.fill: parent
        anchors.margins: well.outside ? -2 : 0
        visible: well.focused
        color: "transparent"
        radius: well.radius + (well.outside ? 2 : 0)
        border.width: 2
        border.color: Kirigami.Theme.textColor
    }
    property bool outside: true // false where a neighbour or an edge would cut the ring
}

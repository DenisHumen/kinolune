// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kinolune.panel

// Everything in the menu that can be pressed: its plate, the pointer, a finger, the keyboard and
// the name for a screen reader.
Item {
    id: press

    default property alias content: inside.data
    property alias well: plate
    property alias radius: plate.radius
    property alias containsMouse: area.containsMouse
    property alias area: area
    property string name
    property string description
    property real reach: 0 // the press counts this far outside
    readonly property bool stop: true

    property bool movable: false // the pointer can take it somewhere

    signal activated
    signal asked(real x, real y) // the right button, or a finger that stays
    signal taken // the pointer begins to drag it

    activeFocusOnTab: true
    Keys.onPressed: event => {
        if ([Qt.Key_Space, Qt.Key_Enter, Qt.Key_Return, Qt.Key_Select].includes(event.key)) {
            event.accepted = true;
            if (!event.isAutoRepeat) {
                activated();
            }
        }
    }
    Accessible.role: Accessible.Button
    Accessible.name: name
    Accessible.description: description
    Accessible.focusable: true
    Accessible.onPressAction: activated()

    Well {
        id: plate
        anchors.fill: parent
        radius: 8
        hovered: area.containsMouse
        pressed: area.pressed
        focused: press.activeFocus
        outside: false
    }
    Item {
        id: inside
        anchors.fill: parent
    }
    MouseArea {
        id: area
        anchors.fill: parent
        anchors.margins: -press.reach
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        property point from
        onPressed: mouse => {
            from = Qt.point(mouse.x, mouse.y);
            // A list scrolls under a finger, not under the pointer.
            preventStealing = press.movable && mouse.source === Qt.MouseEventNotSynthesized;
            if (mouse.button === Qt.RightButton) {
                press.asked(mouse.x + x, mouse.y + y);
            }
        }
        onPressAndHold: mouse => {
            // The pointer has the right button for it, and a long press of the left one is a press.
            mouse.accepted = mouse.source !== Qt.MouseEventNotSynthesized && mouse.button === Qt.LeftButton;
            if (mouse.accepted) {
                press.asked(mouse.x + x, mouse.y + y);
            }
        }
        onPositionChanged: mouse => {
            if (preventStealing && (pressedButtons & Qt.LeftButton)
                && Math.hypot(mouse.x - from.x, mouse.y - from.y) > Application.styleHints.startDragDistance) {
                preventStealing = false;
                press.taken();
            }
        }
        onClicked: mouse => {
            if (mouse.button === Qt.LeftButton) {
                press.activated();
            }
        }
    }
}

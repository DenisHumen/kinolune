// SPDX-License-Identifier: MPL-2.0
import QtQuick

// Anything that can be pressed inside a popup: a plate, pointer, finger, keyboard, wheel of the
// page under it left alone, and a name for a screen reader. Cell is the same for the panel itself.
Item {
    id: press

    default property alias content: inside.data
    property alias well: plate
    property alias radius: plate.radius
    property alias containsMouse: area.containsMouse
    property alias containsPress: area.containsPress
    property string name
    property string description
    property real grow: 0 // how far a press counts outside of what is drawn (36 drawn, 44 pressed)
    property bool checkable: false
    property bool checked: false
    property bool hasMenu: false // has a menu of its own: the right button, or a finger that stays
    property bool movable: false // the pointer can take it somewhere

    signal activated
    signal menuWanted(real x, real y)
    signal taken // the pointer begins to drag it

    activeFocusOnTab: enabled
    Keys.onPressed: event => {
        if ([Qt.Key_Space, Qt.Key_Enter, Qt.Key_Return, Qt.Key_Select].includes(event.key)) {
            event.accepted = true;
            if (!event.isAutoRepeat) {
                activated();
            }
        } else if (event.key === Qt.Key_Menu && hasMenu) {
            event.accepted = true;
            menuWanted(width / 2, height / 2);
        }
    }

    Accessible.role: checkable ? Accessible.CheckBox : Accessible.Button
    Accessible.name: name
    Accessible.description: description
    Accessible.checkable: checkable
    Accessible.checked: checked
    Accessible.focusable: true
    Accessible.onPressAction: activated()
    Accessible.onToggleAction: activated()

    Well {
        id: plate
        anchors.fill: parent
        radius: Look.innerRadius
        hovered: area.containsMouse
        pressed: area.containsPress
        focused: press.activeFocus
    }
    MouseArea {
        id: area
        property point from
        anchors.fill: parent
        anchors.margins: -press.grow
        hoverEnabled: true
        acceptedButtons: press.hasMenu ? Qt.LeftButton | Qt.RightButton : Qt.LeftButton
        onPressed: mouse => {
            from = Qt.point(mouse.x, mouse.y);
            // A list scrolls under a finger, not under the pointer.
            preventStealing = press.movable && mouse.source === Qt.MouseEventNotSynthesized;
            if (mouse.button === Qt.RightButton) {
                press.menuWanted(mouse.x + x, mouse.y + y);
            }
        }
        onPressAndHold: mouse => {
            // The pointer has the right button for a menu: its long press is a press.
            mouse.accepted = press.hasMenu && mouse.source !== Qt.MouseEventNotSynthesized;
            if (mouse.accepted) {
                press.menuWanted(mouse.x + x, mouse.y + y);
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
    Item {
        id: inside
        anchors.fill: parent
    }
}

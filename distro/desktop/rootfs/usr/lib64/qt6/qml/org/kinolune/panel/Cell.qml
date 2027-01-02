// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

// One thing in the panel that can be pressed: 48 high, as wide as what is in it, with its plate,
// pointer, finger, keyboard and name for a screen reader. Every applet of ours is made of it, and
// has "Plasmoid.constraintHints: Plasmoid.CanFillArea": then a press above or below the plate counts.
MouseArea {
    id: cell

    default property alias content: inside.data
    property alias well: plate
    property string name // for a screen reader; also says what has changed
    property string description
    property alias radius: plate.radius // of the view: radius: root.cellRadius
    property real padding: 0 // at the left and right of the content
    readonly property bool vertical: Plasmoid.formFactor === PlasmaCore.Types.Vertical
    readonly property real contentWidth: inside.childrenRect.width

    signal activated

    Layout.minimumWidth: vertical ? 0 : Math.max(Look.cell, Math.ceil(contentWidth + 2 * padding))
    Layout.preferredWidth: Layout.minimumWidth
    Layout.maximumWidth: vertical ? Infinity : Layout.minimumWidth
    Layout.minimumHeight: vertical ? Look.cell : 0
    Layout.maximumHeight: vertical ? Look.cell : Infinity

    // Plasma puts a plate of its own behind an open applet, in one shape for every view: on a round
    // island its corners stand out. Ours, "well.open", has the shape of the view.
    onParentChanged: {
        for (let item = parent; item; item = item.parent) {
            const plate = Array.from(item.children).find(c => c.imagePath === "widgets/tabbar");
            if (plate) {
                plate.visible = false;
                return;
            }
        }
    }

    hoverEnabled: true
    activeFocusOnTab: true
    onClicked: mouse => {
        if (mouse.button === Qt.LeftButton) {
            activated();
        }
    }
    Keys.onPressed: event => {
        if ([Qt.Key_Space, Qt.Key_Enter, Qt.Key_Return, Qt.Key_Select].includes(event.key)) {
            event.accepted = true;
            // A held key must not open and close, or answer the question that it has just opened.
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
        anchors.centerIn: parent
        width: parent.width
        height: Math.min(Look.cell, parent.height)
        hovered: cell.containsMouse
        pressed: cell.pressed && (cell.pressedButtons & Qt.LeftButton)
        // A press with the pointer gives no focus, so the ring is for the keyboard only.
        focused: cell.activeFocus
    }
    Item {
        id: inside
        anchors.centerIn: plate
        width: childrenRect.width
        height: plate.height
    }
}

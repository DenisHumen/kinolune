// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

// The window over a program. Two kinds: what the pointer calls after 400 ms, pictures of its
// windows, which takes no keys and goes with the pointer; and what a press opens, a list.
Item {
    id: popup

    property var tasks
    property var words
    readonly property Item cell: pressed.visible ? pressed.visualParent : null // whose list is open
    property Item over: null // the cell under the pointer

    function point(item, on) {
        if (on) {
            over = item;
            gone.stop();
            // From one program to the next there is nothing to wait for.
            hovered.visible ? look() : soon.restart();
        } else if (over === item) {
            soon.stop();
            gone.restart();
        }
    }
    function look() {
        if (!over || pressed.visible || !Plasmoid.configuration.showToolTips || over.windows.length === 0) {
            hovered.visible = false;
            return;
        }
        hovered.row = over.index;
        hovered.visualParent = over;
        hovered.visible = true;
    }
    function quiet() {
        soon.stop();
        hovered.visible = false;
    }
    function toggle(item, kind, row) {
        quiet();
        if (pressed.visible && pressed.visualParent === item || pressed.closedFor === item) {
            pressed.visible = false;
            return;
        }
        pressed.kind = kind;
        pressed.row = row;
        pressed.visualParent = item;
        pressed.visible = true;
    }

    Timer {
        id: soon
        interval: 400
        onTriggered: popup.look()
    }
    Timer {
        id: gone
        interval: 250 // time to reach the pictures
        onTriggered: if (!pictures.hovered) { hovered.visible = false; popup.over = null; }
    }

    PlasmaCore.PopupPlasmaWindow {
        id: hovered
        property int row: -1
        flags: Qt.ToolTip | Qt.FramelessWindowHint | Qt.WindowDoesNotAcceptFocus | Qt.WindowStaysOnTopHint
        popupDirection: popup.way
        margin: 8
        floating: true
        animated: false
        width: pictures.implicitWidth + leftPadding + rightPadding
        height: pictures.implicitHeight + topPadding + bottomPadding
        mainItem: Pictures {
            id: pictures
            tasks: popup.tasks
            words: popup.words
            row: hovered.visible ? hovered.row : -1
            onHoveredChanged: hovered ? gone.stop() : gone.restart()
            onDone: popup.quiet()
        }
    }

    readonly property int way: Plasmoid.location === PlasmaCore.Types.TopEdge ? Qt.BottomEdge
        : Plasmoid.location === PlasmaCore.Types.LeftEdge ? Qt.RightEdge : Plasmoid.location === PlasmaCore.Types.RightEdge ? Qt.LeftEdge : Qt.TopEdge

    PlasmaCore.PopupPlasmaWindow {
        id: pressed
        property string kind: "windows"
        property int row: -1
        // A press on the cell first takes the focus away and closes the list; that press must not
        // open it again.
        property Item closedFor: null
        popupDirection: popup.way
        margin: 8
        floating: true
        animated: true
        // By hand: for a moment after it opens no window has the keyboard.
        onActiveChanged: active ? leave.stop() : leave.restart()
        width: rows.implicitWidth + leftPadding + rightPadding
        height: rows.implicitHeight + topPadding + bottomPadding
        onVisibleChanged: {
            if (visible) {
                requestActivate();
                rows.begin();
            } else {
                closedFor = visualParent as Item;
                forget.restart();
            }
        }
        mainItem: Rows {
            id: rows
            tasks: popup.tasks
            words: popup.words
            kind: pressed.kind
            row: pressed.row
            onDone: pressed.visible = false
        }
    }
    Timer {
        id: leave
        interval: 100
        onTriggered: if (!pressed.active) pressed.visible = false
    }
    Timer {
        id: forget
        interval: 200
        onTriggered: pressed.closedFor = null
    }
}

// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore

import org.kinolune.panel

// One program of the list: icon, marks of its windows, badge; pointer, finger, keys and menu.
Cell {
    id: cell

    required property var model
    required property int index

    property var windows: []
    readonly property bool starting: model.IsStartup === true
    readonly property bool active: model.IsActive === true
    readonly property string title: model.AppName || model.display || ""
    readonly property var said: {
        const all = root.programs?.said ?? {};
        return all[model.AppId] ?? all[String(model.StorageId ?? "").replace(/\.desktop$/, "")] ?? null;
    }
    readonly property real progress: said?.progress ?? -1
    readonly property int calls: said?.count ?? 0
    readonly property bool asks: model.IsDemandingAttention === true || (said?.urgent ?? false)
    readonly property real place: index * root.drawnStep
    readonly property bool held: list.dragged === cell
    property point from
    property bool moved: false // this press became a move, a menu or a drag: no click at its end
    property var picked: null // the menu, while it is open

    visible: index < root.shown
    width: root.vertical ? parent.width : root.drawnCell
    height: root.vertical ? Look.cell : parent.height
    z: held ? 1 : 0
    x: root.vertical ? 0 : place
    y: root.vertical ? place : 0
    // Only while somebody moves a program: a new window does not push the row about.
    Behavior on x { enabled: list.dragged !== null && !cell.held; NumberAnimation { duration: Kirigami.Units.shortDuration; easing.type: Easing.OutCubic } }
    Behavior on y { enabled: list.dragged !== null && !cell.held; NumberAnimation { duration: Kirigami.Units.shortDuration; easing.type: Easing.OutCubic } }

    radius: root.block.cellRadius
    activeFocusOnTab: index === Math.min(list.current, root.shown - 1)
    onActiveFocusChanged: if (activeFocus) list.current = index
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    pressAndHoldInterval: 500
    well.inUse: active
    well.open: root.popup.cell === cell
    well.hovered: containsMouse || list.fileOver === index || picked !== null

    name: [title, starting ? root.say("starting") : windows.length > 1 ? root.say("windows", windows.length) : "",
        calls > 0 ? root.say("notices", calls) : asks ? root.say("answer") : "",
        progress >= 0 ? root.say("done", Math.round(progress * 100)) : "", active ? root.say("inUse") : ""].filter(Boolean).join(", ")
    description: windows.length === 1 && windows[0].title !== title ? windows[0].title : ""

    function look() {
        // A row that is leaving has no model any more.
        windows = model && root.tasks ? root.tasks.windowsOf(index) : [];
        publish();
    }
    // KWin lets a window shrink into its icon.
    function publish() {
        if (windows.length && visible) {
            const at = root.tasks.makeModelIndex(index);
            root.tasks.requestPublishDelegateGeometry(at, Qt.rect(x, y, width, height), cell);
        }
    }
    Component.onCompleted: look()
    Timer {
        // Ten changes of one moment are one look. Not Qt.callLater: that also comes to a cell that
        // has just been taken away.
        id: fresh
        interval: 0
        onTriggered: cell.look()
    }
    onIndexChanged: fresh.restart()
    onVisibleChanged: fresh.restart()
    Connections {
        target: root.tasks
        function onWindowsChanged(row) { if (row === cell.index) fresh.restart(); }
        function onRowsInserted(parent) { if (parent.valid && parent.row === cell.index) fresh.restart(); }
        function onRowsRemoved(parent) { if (parent.valid && parent.row === cell.index) fresh.restart(); }
    }

    function press() {
        root.popup.quiet();
        if (starting) {
            return;
        }
        if (windows.length > 1) {
            root.popup.toggle(cell, "windows", index);
        } else if (windows.length === 1 && windows[0].active) {
            root.tasks.requestToggleMinimized(windows[0].at);
        } else if (windows.length === 1) {
            root.tasks.show(windows[0]);
        } else {
            root.tasks.requestActivate(root.tasks.makeModelIndex(index));
        }
    }
    function another() {
        if (model.CanLaunchNewInstance || model.IsLauncher) {
            root.tasks.requestNewInstance(root.tasks.makeModelIndex(index));
        }
    }
    function menu() {
        root.popup.quiet();
        picked = menuOf.createObject(cell, { program: cell, visualParent: above });
        picked.fill();
        picked.openRelative();
    }

    onActivated: if (!moved) press()
    onPressed: mouse => {
        from = Qt.point(mouse.x, mouse.y);
        moved = false;
        root.popup.quiet();
        if (mouse.button === Qt.RightButton) {
            menu();
        }
    }
    onClicked: mouse => {
        if (mouse.button === Qt.MiddleButton || (mouse.button === Qt.LeftButton && mouse.modifiers & Qt.ShiftModifier)) {
            another();
        }
    }
    onPressAndHold: mouse => {
        // A finger has no right button. A held pointer waits for a drag.
        if (mouse.source !== Qt.MouseEventNotSynthesized && !held) {
            moved = true;
            menu();
        }
    }
    onPositionChanged: mouse => {
        if (!(pressedButtons & Qt.LeftButton) || picked) {
            return;
        }
        const way = root.vertical ? mouse.y - from.y : mouse.x - from.x;
        if (!held && Math.abs(way) > 8) {
            moved = true;
            preventStealing = true;
            list.dragged = cell;
        }
        if (held) {
            const axis = root.vertical ? "y" : "x";
            cell[axis] = Math.max(0, Math.min((root.shown - 1) * root.drawnStep, cell[axis] + way));
            const to = Math.round(cell[axis] / root.drawnStep);
            if (to !== index) {
                root.tasks.move(index, to);
            }
        }
    }
    onReleased: drop()
    onCanceled: drop()
    function drop() {
        if (held) {
            x = Qt.binding(() => root.vertical ? 0 : place);
            y = Qt.binding(() => root.vertical ? place : 0);
            list.dragged = null;
            preventStealing = false;
            root.tasks.syncLaunchers();
        }
    }
    onContainsMouseChanged: root.popup.point(cell, containsMouse && !pressed && !picked)

    Keys.onLeftPressed: list.go(index, -1)
    Keys.onRightPressed: list.go(index, 1)
    Keys.onUpPressed: if (windows.length) root.popup.toggle(cell, "windows", index)
    Keys.onMenuPressed: menu()

    Item {
        width: Look.cell
        height: Look.cell

        Kirigami.Icon {
            x: 7
            y: 4
            width: 34
            height: 34
            roundToIconSize: false
            animated: false
            source: root.redraw ? "" : cell.model.decoration
            opacity: cell.starting ? 0.5 : 1
            scale: cell.pressed && !cell.held && (cell.pressedButtons & Qt.LeftButton) ? 0.94 : 1
        }
        Marks {
            x: 7
            y: Look.cell - 3 - height
            count: cell.starting ? 1 : cell.windows.length
            active: cell.windows.findIndex(w => w.active)
            progress: cell.progress
        }
        Badge {
            id: badge
            x: Look.cell - 1 - width
            y: 1
            count: cell.calls
            call: cell.asks && cell.calls === 0
            Rectangle {
                // A rim of the plate keeps the badge off the icon.
                z: -1
                anchors.fill: parent
                anchors.margins: -2
                radius: height / 2
                color: Kirigami.Theme.backgroundColor
            }
        }
    }

    Item {
        // The menu stands as far over the panel as every popup.
        id: above
        y: -12 // the menu has 4 of its own
        width: parent.width
        height: parent.height
    }
    Component {
        id: menuOf
        ProgramMenu {}
    }
}

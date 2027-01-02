// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Templates as T

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// Programs, seven in a row. The pinned ones can be dragged to another place, to the panel and to
// the desktop; Ctrl and an arrow move them from the keyboard.
GridView {
    id: grid

    required property var menu
    property bool all: false
    readonly property bool stop: true

    cellWidth: Math.floor(width / Math.max(3, Math.min(7, Math.floor(width / 100))))
    cellHeight: 110
    clip: contentHeight > height
    boundsBehavior: Flickable.StopAtBounds
    activeFocusOnTab: count > 0
    keyNavigationEnabled: true
    highlightFollowsCurrentItem: true
    reuseItems: true
    cacheBuffer: 220
    T.ScrollBar.vertical: Scroller { list: grid }
    move: Transition {
        NumberAnimation { properties: "x,y"; duration: Kirigami.Units.shortDuration > 0 ? 160 : 0; easing.type: Easing.OutCubic }
    }
    displaced: move

    Accessible.role: Accessible.List
    Accessible.name: menu.say(all ? "all" : "pinned")

    Item {
        id: dragged
        property int row: -1
        Drag.dragType: Drag.Automatic
        Drag.supportedActions: Qt.CopyAction | Qt.LinkAction | Qt.MoveAction
        Drag.hotSpot: Qt.point(24, 24)
        Drag.onDragFinished: {
            row = -1;
            Drag.active = false;
        }
    }
    DropArea {
        parent: grid
        anchors.fill: parent
        enabled: !grid.all && dragged.row >= 0
        onPositionChanged: drag => {
            const to = grid.indexAt(drag.x, drag.y + grid.contentY);
            if (to >= 0 && to !== dragged.row) {
                grid.menu.programs.move(dragged.row, to);
                dragged.row = to;
            }
        }
    }

    readonly property int columns: Math.max(1, Math.floor(width / cellWidth))
    // From above or below the nearest one is taken.
    function enter(x, fromBelow) {
        const column = Math.max(0, Math.min(columns - 1, Math.floor(x / cellWidth)));
        const first = fromBelow ? indexAt(5, contentY + height - 5) : indexAt(5, contentY + 5);
        const row = first < 0 ? (fromBelow ? Math.floor((count - 1) / columns) : 0) : Math.floor(first / columns);
        currentIndex = Math.min(count - 1, row * columns + column);
    }
    Keys.onPressed: event => {
        const step = { [Qt.Key_Left]: -1, [Qt.Key_Right]: 1, [Qt.Key_Up]: -columns, [Qt.Key_Down]: columns }[event.key];
        if (step && (event.modifiers & Qt.ControlModifier)) {
            const to = currentIndex + step;
            if (!all && to >= 0 && to < count) {
                menu.programs.move(currentIndex, to);
                currentIndex = to;
                currentItem.Accessible.announce(`${currentItem.name}, ${to + 1}`);
            }
        } else if ([Qt.Key_Space, Qt.Key_Enter, Qt.Key_Return, Qt.Key_Select].includes(event.key)) {
            if (!event.isAutoRepeat && currentItem) {
                currentItem.activated();
            }
        } else if (event.key === Qt.Key_Menu || (event.key === Qt.Key_F10 && (event.modifiers & Qt.ShiftModifier))) {
            currentItem?.ask();
        } else {
            return;
        }
        event.accepted = true;
    }

    delegate: Touchable {
        id: tile

        required property var model
        required property int index

        width: grid.cellWidth
        height: grid.cellHeight
        radius: Look.innerRadius
        activeFocusOnTab: false
        name: model.display ?? ""
        description: [fresh.visible ? grid.menu.say("isNew") : "", model.description ?? ""].filter(t => t !== "").join(", ")
        Accessible.role: Accessible.ListItem
        well.focused: GridView.isCurrentItem && grid.activeFocus
        opacity: dragged.row === index && dragged.Drag.active ? 0.4 : 1

        onActivated: {
            if (grid.menu.programs.trigger(grid.model, index)) {
                grid.menu.close();
            }
        }
        function ask(x, y) {
            grid.currentIndex = index;
            grid.menu.ask(grid.menu.actionsOf(model.favoriteId ?? "", model.actionList ?? [],
                (id, argument) => grid.menu.programs.trigger(grid.model, index, id, argument), grid.all ? undefined : index), tile, x, y);
        }

        hasMenu: true
        onMenuWanted: (x, y) => ask(x, y)
        movable: true
        onTaken: icon.grabToImage(result => {
            dragged.Drag.imageSource = result.url;
            dragged.Drag.mimeData = { "text/uri-list": String(tile.model.url) };
            dragged.row = tile.index;
            dragged.Drag.active = true;
        })

        Kirigami.Icon {
            id: icon
            anchors.horizontalCenter: parent.horizontalCenter
            y: 12
            width: 48
            height: 48
            roundToIconSize: false
            source: tile.model.decoration
        }
        PanelText {
            y: 68
            x: 4
            width: parent.width - 8
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignTop
            role: "second"
            color: Kirigami.Theme.textColor
            font.weight: Font.Medium
            wrapMode: Text.Wrap
            maximumLineCount: 2
            text: tile.name
        }
        // Put in during the last three days.
        Rectangle {
            id: fresh
            visible: tile.model.isNewlyInstalled === true
            x: icon.x + icon.width - 7
            y: icon.y - 3
            width: 10
            height: 10
            radius: 5
            color: Kirigami.Theme.textColor
            border.width: 2
            border.color: Kirigami.Theme.backgroundColor
        }
    }
}

// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// The cells. They stand by their number, so a program that is dragged pushes the others aside.
FocusScope {
    id: list

    readonly property var tasks: root.tasks
    readonly property real length: root.shown * root.drawnStep + (root.shown < root.count ? root.drawnCell : -Look.gap)
    property Item dragged: null
    property int current: 0 // the program that Tab comes to
    property int fileOver: -1 // a file is held over this one

    Accessible.role: Accessible.PageTabList
    Accessible.name: root.say("settings")

    function ask(place) {
        const cell = cells.itemAt(place);
        if (cell) {
            cell.press();
        }
    }
    // From one cell to the next: the last one is "+N".
    function go(from, by) {
        const to = from + by;
        if (to >= 0 && to < root.shown) {
            cells.itemAt(to).forceActiveFocus(Qt.TabFocusReason);
        } else if (to === root.shown && more.visible) {
            more.forceActiveFocus(Qt.TabFocusReason);
        }
    }

    Item {
        id: strip
        width: root.vertical ? parent.width : list.length
        height: root.vertical ? list.length : parent.height
        anchors.centerIn: parent

        Repeater {
            id: cells
            model: root.tasks
            Program {}
        }

        Cell {
            id: more
            readonly property int hidden: root.count - root.shown
            readonly property bool used: {
                root.tasks?.activeTask;
                return Array.from({ length: hidden }, (_, i) => cells.itemAt(root.shown + i)).some(c => c?.active);
            }

            visible: hidden > 0
            x: root.vertical ? 0 : root.shown * root.drawnStep
            y: root.vertical ? root.shown * root.drawnStep : 0
            width: root.vertical ? strip.width : root.drawnCell
            height: root.vertical ? Look.cell : strip.height
            radius: root.block.cellRadius
            name: root.say("more", hidden)
            well.raised: 1
            well.inUse: used
            well.open: root.popup.cell === more
            Keys.onLeftPressed: list.go(root.shown, -1)
            onActivated: root.popup.toggle(more, "more", -1)

            Item {
                width: Look.cell
                height: Look.cell
                PanelText {
                    anchors.centerIn: parent
                    font.pixelSize: 14
                    text: "+" + more.hidden
                }
            }
        }
    }

    // A file held over a program brings its window up, so it can be dropped there; dropped on the
    // icon it opens in the program. A program dropped here is pinned.
    DropArea {
        id: drop
        anchors.fill: strip
        keys: ["text/uri-list"]

        function at(event) {
            const place = Math.floor((root.vertical ? event.y : event.x) / root.drawnStep);
            return place >= 0 && place < root.shown ? place : -1;
        }
        function isProgram(urls) {
            return urls.length > 0 && Array.from(urls).every(url => String(url).endsWith(".desktop") && (root.programs?.info.isProgram(url) ?? true));
        }
        onPositionChanged: event => {
            const place = at(event);
            if (place !== list.fileOver) {
                list.fileOver = place;
                raise.restart();
            }
        }
        onExited: {
            list.fileOver = -1;
            raise.stop();
        }
        onDropped: event => {
            const place = at(event), urls = Array.from(event.urls);
            if (isProgram(urls)) {
                urls.forEach(url => root.tasks.requestAddLauncher(url));
            } else if (place >= 0) {
                root.tasks.requestOpenUrls(root.tasks.makeModelIndex(place), urls);
            }
            event.accept(Qt.CopyAction);
            exited();
        }
    }
    Timer {
        id: raise
        interval: 500
        onTriggered: {
            const windows = list.fileOver >= 0 ? root.tasks.windowsOf(list.fileOver) : [];
            if (windows.length) {
                root.tasks.show(windows.reduce((last, w) => w.used > last.used ? w : last));
            }
        }
    }
}

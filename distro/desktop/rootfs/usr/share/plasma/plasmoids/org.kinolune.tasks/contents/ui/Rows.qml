// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// What a press on a program with several windows, or on "+N", opens: one row for each. Arrows,
// Enter, Delete closes a window.
PopupFrame {
    id: rows

    property var tasks
    property var words
    property string kind: "windows" // or "more"
    property int row: -1
    property var entries: []
    readonly property real most: Math.floor((Screen.height * 0.6) / 40) * 40

    signal done

    contentWidth: 360
    spacing: 8
    heading: kind === "more" ? words("moreTitle") : row >= 0 ? tasks.data(tasks.makeModelIndex(row), tasks.roles.AppName) ?? "" : ""
    implicitWidth: contentWidth + 2 * inset
    implicitHeight: 2 * inset + 20 + spacing + Math.min(most, Math.max(1, entries.length) * 40)

    function begin() {
        look();
        const used = entries.findIndex(e => e.active);
        view.currentIndex = Math.max(0, used);
        view.forceActiveFocus();
    }
    function look() {
        if (kind === "more") {
            entries = Array.from({ length: Math.max(0, root.count - root.shown) }, (_, i) => {
                const at = tasks.makeModelIndex(root.shown + i), windows = tasks.windowsOf(root.shown + i);
                return {
                    place: root.shown + i, title: tasks.data(at, tasks.roles.AppName) ?? "", icon: tasks.data(at, 1), windows: windows,
                    active: windows.some(w => w.active)
                };
            });
        } else {
            entries = row >= 0 ? tasks.windowsOf(row) : [];
        }
        if (entries.length === 0) {
            done();
        }
    }
    function choose(entry) {
        // Of a program with several windows the last used one.
        const windows = kind === "more" ? entry.windows : [entry];
        done();
        if (windows.length) {
            tasks.show(windows.reduce((last, w) => w.used > last.used ? w : last));
        } else {
            tasks.requestActivate(tasks.makeModelIndex(entry.place));
        }
    }
    Timer {
        id: fresh
        interval: 0
        onTriggered: rows.look()
    }
    Connections {
        target: root.popup.cell ? rows.tasks : null
        function onWindowsChanged() { fresh.restart(); }
        function onRowsRemoved() { fresh.restart(); }
    }

    ListView {
        id: view
        implicitWidth: rows.contentWidth
        implicitHeight: Math.min(rows.most, rows.entries.length * 40)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: rows.entries.length
        keyNavigationEnabled: true
        keyNavigationWraps: true
        highlightFollowsCurrentItem: true
        highlightMoveDuration: 0
        Keys.onEscapePressed: rows.done()
        Keys.onReturnPressed: rows.choose(rows.entries[currentIndex])
        Keys.onEnterPressed: rows.choose(rows.entries[currentIndex])
        Keys.onSpacePressed: rows.choose(rows.entries[currentIndex])
        Keys.onDeletePressed: if (rows.kind === "windows") rows.tasks.requestClose(rows.entries[currentIndex].at)
        Accessible.role: Accessible.List
        Accessible.name: rows.heading

        delegate: MouseArea {
            id: line
            required property int index
            readonly property var entry: rows.entries[index] ?? null
            readonly property bool under: containsMouse || shut.containsMouse

            width: view.width
            height: 40
            hoverEnabled: true
            onClicked: rows.choose(entry)
            Accessible.role: Accessible.ListItem
            Accessible.name: entry?.title ?? ""
            Accessible.focusable: true
            Accessible.focused: ListView.isCurrentItem && view.activeFocus
            Accessible.onPressAction: rows.choose(entry)

            Well {
                anchors.fill: parent
                radius: Look.innerRadius
                hovered: line.under || line.ListView.isCurrentItem
                pressed: line.pressed
            }
            Kirigami.Icon {
                x: 8
                anchors.verticalCenter: parent.verticalCenter
                width: 24
                height: 24
                visible: rows.kind === "more"
                source: line.entry?.icon ?? ""
            }
            Marks {
                // The same marks as under the icon: which of them this window is.
                x: 8
                width: 24
                anchors.verticalCenter: parent.verticalCenter
                visible: rows.kind === "windows"
                count: 1
                active: line.entry?.active ? 0 : -1
            }
            PanelText {
                x: 42
                width: parent.width - x - 40
                anchors.verticalCenter: parent.verticalCenter
                role: "body"
                text: line.entry?.title ?? ""
                font.weight: line.entry?.active ? Font.DemiBold : Font.Normal
                opacity: line.entry?.minimized ? 0.72 : 1
            }
            Marks {
                x: parent.width - 34 - 4
                anchors.verticalCenter: parent.verticalCenter
                visible: rows.kind === "more"
                count: line.entry?.windows?.length ?? 0
                active: (line.entry?.windows ?? []).findIndex(w => w.active)
            }
            MouseArea {
                id: shut
                x: parent.width - width - 4
                anchors.verticalCenter: parent.verticalCenter
                width: 32
                height: 32
                hoverEnabled: true
                visible: rows.kind === "windows" && (line.under || line.ListView.isCurrentItem)
                onClicked: rows.tasks.requestClose(line.entry.at)
                Accessible.role: Accessible.Button
                Accessible.name: rows.words("closeWindow", line.entry?.title ?? "")
                Well {
                    anchors.fill: parent
                    radius: 8
                    hovered: parent.containsMouse
                    pressed: parent.pressed
                }
                Glyph { anchors.centerIn: parent; name: "close"; size: 16 }
            }
        }
    }
}

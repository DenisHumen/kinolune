// SPDX-License-Identifier: MPL-2.0
import QtQuick

// The programs of other people, one under another.
Column {
    id: list

    required property var host
    readonly property var tray: host.backends.tray

    Repeater {
        model: list.tray?.rows ?? null
        ListRow {
            id: row
            required property var model
            required property int index
            width: list.width
            implicitHeight: 40
            picture: list.tray.picture(model)
            title: list.tray.name(model)
            news: list.tray.news(model)
            trailing: list.tray.calls(model) ? "notification" : ""
            hasMenu: true
            onActivated: if (list.tray.open(model, index, row)) list.host.close()
            onMenuWanted: (x, y) => list.tray.menu(model, index, row, x, y)
        }
    }
}

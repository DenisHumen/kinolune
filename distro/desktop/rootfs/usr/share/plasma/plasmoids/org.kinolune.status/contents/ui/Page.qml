// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kinolune.panel

// A list inside the popup of the state: the way back, a heading, and what it is about.
ColumnLayout {
    id: page

    required property var host // StatePopup
    property string heading
    property string settings // a page of the system settings
    property string settingsName
    default property alias rows: body.data
    property alias corner: corner.data

    spacing: 0

    RowLayout {
        Layout.fillWidth: true
        Layout.bottomMargin: 12
        spacing: 8
        Press {
            Layout.preferredWidth: 36
            Layout.preferredHeight: 36
            Layout.leftMargin: -6 // the arrow stands on the left edge, its plate hangs over
            grow: 4
            name: page.host.say("back")
            onActivated: page.host.go("")
            Glyph { anchors.centerIn: parent; name: "back"; size: 20 }
        }
        PanelText {
            Layout.fillWidth: true
            role: "heading"
            text: page.heading
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }
        Row { id: corner; spacing: 8 }
    }
    ColumnLayout {
        id: body
        Layout.fillWidth: true
        spacing: 0
    }
    Item { Layout.fillHeight: true }
    ListRow {
        Layout.fillWidth: true
        Layout.topMargin: 12
        visible: page.settings !== "" && page.host.backends.session !== null
        sign: "settings"
        title: page.settingsName
        onActivated: page.host.settings(page.settings)
    }
}

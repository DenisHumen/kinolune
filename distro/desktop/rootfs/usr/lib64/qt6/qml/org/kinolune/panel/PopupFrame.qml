// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts
import QtQuick.Window

import org.kde.kirigami as Kirigami

// What stands in every popup of the panel: a width of the design, 16 (or 20) from the edge, a
// heading with room for a button at its right, and the parts one under another. The glass and its
// round corners are those of the theme. Set it as the fullRepresentation of an applet.
Item {
    id: frame

    default property alias content: column.data
    property alias spacing: column.spacing
    property alias trailing: corner.data // at the right of the heading
    property Block block: null // of the applet, when this is its popup
    property string heading
    property real contentWidth: 360
    property real padding: Look.popupPadding
    // The theme already keeps 8 (theme/plasma_style.py, popup).
    readonly property real inset: padding - 8

    Window.onWindowChanged: block?.hang(Window.window)

    Layout.minimumWidth: contentWidth + 2 * inset
    Layout.preferredWidth: Layout.minimumWidth
    Layout.maximumWidth: Layout.minimumWidth
    Layout.minimumHeight: column.implicitHeight + 2 * inset
    Layout.preferredHeight: Layout.minimumHeight
    Layout.maximumHeight: Layout.minimumHeight

    ColumnLayout {
        id: column
        anchors.fill: parent
        anchors.margins: frame.inset
        spacing: 12

        RowLayout {
            Layout.fillWidth: true
            visible: frame.heading !== ""
            PanelText {
                Layout.fillWidth: true
                role: "heading"
                text: frame.heading
                Accessible.role: Accessible.Heading
                Accessible.name: text
            }
            Row { id: corner }
        }
    }
}

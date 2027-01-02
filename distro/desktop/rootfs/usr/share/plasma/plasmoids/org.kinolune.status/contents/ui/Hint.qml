// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kinolune.panel

// A sentence on a page, also for a screen reader.
PanelText {
    Layout.fillWidth: true
    Layout.leftMargin: 8
    Layout.rightMargin: 8
    role: "second"
    wrapMode: Text.Wrap
    visible: text !== ""
    Accessible.role: Accessible.StaticText
    Accessible.name: text
}

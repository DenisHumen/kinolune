// SPDX-License-Identifier: MPL-2.0
import QtQuick.Layouts

Page {
    id: page
    heading: page.host.say("background")
    TrayRows { Layout.fillWidth: true; Layout.leftMargin: -4; Layout.rightMargin: -4; host: page.host }
}

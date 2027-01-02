// SPDX-License-Identifier: MPL-2.0
import QtQuick.Layouts

Page {
    id: page
    heading: page.host.say("background")
    TrayRows { Layout.fillWidth: true; host: page.host }
}

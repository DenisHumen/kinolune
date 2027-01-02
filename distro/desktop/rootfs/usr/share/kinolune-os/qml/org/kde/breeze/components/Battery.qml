// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.private.battery
import org.kde.plasma.workspace.components as PW

RowLayout {
    id: root

    property real fontSize: Kirigami.Theme.defaultFont.pointSize

    spacing: 8
    visible: control.hasInternalBatteries

    BatteryControlModel {
        id: control
    }

    PW.BatteryIcon {
        pluggedIn: control.pluggedIn
        hasBattery: control.hasCumulative
        percent: control.percent
        Layout.preferredWidth: 24
        Layout.preferredHeight: 24
    }

    Text {
        text: i18nd("plasma_lookandfeel_org.kde.lookandfeel", "%1%", control.percent)
        textFormat: Text.PlainText
        color: Look.text
        font.family: Kirigami.Theme.defaultFont.family
        font.pointSize: root.fontSize
        font.features: ({ "tnum": 1 })
        Accessible.name: i18nd("plasma_lookandfeel_org.kde.lookandfeel", "Battery at %1%", control.percent)
    }
}

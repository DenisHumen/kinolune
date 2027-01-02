// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.clock as PlasmaClock

ColumnLayout {
    id: root

    readonly property real unit: Kirigami.Theme.defaultFont.pointSize / 10

    spacing: 4

    Text {
        Layout.alignment: Qt.AlignHCenter
        text: Qt.formatTime(source.dateTime, Qt.locale(), Locale.ShortFormat)
        textFormat: Text.PlainText
        color: Look.text
        font.family: Kirigami.Theme.defaultFont.family
        font.pointSize: 57 * root.unit
        font.weight: Font.DemiBold
        font.letterSpacing: -1.5
        font.features: ({ "tnum": 1 })
        renderType: Text.NativeRendering
    }

    Text {
        Layout.alignment: Qt.AlignHCenter
        text: Qt.formatDate(source.dateTime, Qt.locale(), Locale.LongFormat)
        textFormat: Text.PlainText
        color: Look.textDate
        font.family: Kirigami.Theme.defaultFont.family
        font.pointSize: 16.5 * root.unit
        font.weight: Font.Medium
        renderType: Text.NativeRendering
    }

    PlasmaClock.Clock {
        id: source
        trackSeconds: Qt.locale().timeFormat(Locale.ShortFormat).includes("s")
    }
}

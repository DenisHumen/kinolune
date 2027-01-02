// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// Text of the panel and of its popups, in the font of the person. Sizes are pixels because the
// panel has a fixed height; the scale of the screen makes them larger.
Text {
    property string role: "title" // title, second, heading, clock, badge, body

    readonly property var look: ({
        title: [13, 18, Font.DemiBold, 0], second: [12, 16, Font.Normal, 0], heading: [15, 20, Font.DemiBold, 0],
        clock: [26, 32, Font.DemiBold, -0.52], badge: [11, 18, Font.DemiBold, 0], body: [13, 20, Font.Normal, 0]
    })[role]

    color: role === "second" ? Look.second(Kirigami.Theme.textColor) : Kirigami.Theme.textColor
    font.family: Kirigami.Theme.defaultFont.family
    font.pixelSize: look[0]
    font.weight: look[2]
    font.letterSpacing: look[3]
    font.features: ({ "tnum": 1 })
    lineHeight: look[1]
    lineHeightMode: Text.FixedHeight
    verticalAlignment: Text.AlignVCenter
    elide: Text.ElideRight
    textFormat: Text.PlainText // never markup from a title of somebody
}

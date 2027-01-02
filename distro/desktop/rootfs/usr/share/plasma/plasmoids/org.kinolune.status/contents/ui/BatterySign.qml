// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// A battery with its charge in it; while it charges, a bolt in place of the level.
Image {
    id: sign

    property int percent: 0
    property bool charging: false
    readonly property color ink: Kirigami.Theme.textColor
    readonly property string paint: `rgb(${Math.round(ink.r * 255)},${Math.round(ink.g * 255)},${Math.round(ink.b * 255)})`

    width: 22
    height: 20
    sourceSize: Qt.size(Math.round(width * Screen.devicePixelRatio), Math.round(height * Screen.devicePixelRatio))
    source: "data:image/svg+xml;utf8," + encodeURIComponent(
        `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 26.4 24"><g fill="none" stroke="${paint}" stroke-width="1.92" `
        + `stroke-linecap="round" stroke-linejoin="round"><rect x="2" y="6" width="19" height="12" rx="3.5"/><path d="M24 10.5v3"/>`
        + (charging ? `<path d="M12.300 8.800 9.600 12.200h3.800l-2.700 3.400" stroke-width="1.6"/></g>`
            : `</g><rect x="5" y="9" width="${(13 * Math.max(0.08, percent / 100)).toFixed(2)}" height="6" rx="1.2" fill="${paint}"/>`) + `</svg>`)
    Accessible.ignored: true
}

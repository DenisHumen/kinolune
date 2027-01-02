// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// Waves as far as the signal reaches; the rest of them stays, pale. The lines are those of the
// sign "wifi" (Lucide, ISC).
Image {
    id: sign

    property int strength: 100
    property real size: 20
    readonly property color ink: Kirigami.Theme.textColor
    readonly property string paint: `rgb(${Math.round(ink.r * 255)},${Math.round(ink.g * 255)},${Math.round(ink.b * 255)})`
    function wave(path, from) { return `<path d="${path}"${strength >= from ? "" : ` stroke-opacity="0.35"`}/>`; }

    width: size
    height: size
    sourceSize: Qt.size(Math.round(size * Screen.devicePixelRatio), Math.round(size * Screen.devicePixelRatio))
    source: "data:image/svg+xml;utf8," + encodeURIComponent(
        `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><g fill="none" stroke="${paint}" stroke-width="1.92" `
        + `stroke-linecap="round" stroke-linejoin="round"><path d="M12 20h.01"/>`
        + wave("M8.5 16.43a5 5 0 0 1 7 0", 15) + wave("M5 12.859a10 10 0 0 1 14 0", 40) + wave("M2 8.82a15 15 0 0 1 20 0", 65) + `</g></svg>`)
    Accessible.ignored: true
}

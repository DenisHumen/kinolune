// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Window

import org.kde.kirigami as Kirigami

import "glyphs.js" as Glyphs

// One sign of the set of the app by its name (glyphs.js, made by theme/icons.py). The line keeps
// its weight on the screen at any size, which an icon of a theme cannot do.
Image {
    id: glyph

    property string name
    property real size: 20
    property color color: Kirigami.Theme.textColor
    property bool filled: false // play, pause, next
    property real stroke: Look.stroke(size)

    readonly property string ink: `rgb(${Math.round(color.r * 255)},${Math.round(color.g * 255)},${Math.round(color.b * 255)})`
    readonly property string body: (Glyphs.signs[name] ?? "").replace(/currentColor/g, ink)

    width: size
    height: size
    // Real pixels, or the sign is soft on a screen of 150 %.
    sourceSize: Qt.size(Math.round(size * Screen.devicePixelRatio), Math.round(size * Screen.devicePixelRatio))
    opacity: color.a
    source: body === "" ? "" : "data:image/svg+xml;utf8," + encodeURIComponent(
        `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24"><g fill="${filled ? ink : "none"}" `
        + `stroke="${ink}" stroke-width="${(stroke * 24 / size).toFixed(3)}" stroke-linecap="round" stroke-linejoin="round">${body}</g></svg>`)

    Accessible.ignored: true
}

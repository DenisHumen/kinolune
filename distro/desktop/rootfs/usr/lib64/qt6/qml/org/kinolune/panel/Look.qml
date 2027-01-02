// SPDX-License-Identifier: MPL-2.0
pragma Singleton

import QtQuick

// Sizes of the panel in logical pixels and what becomes of the colour of the text
// (docs/design/os-v3/panel/README.md). No colour of ours is written here: every one comes from
// Kirigami.Theme of the place where it is drawn, so the parts are right in Breeze as well.
QtObject {
    readonly property int cell: 48
    readonly property int cellRadius: 16
    readonly property int gap: 4
    readonly property int popupPadding: 16
    readonly property int popupRadius: 20
    readonly property int innerRadius: 12
    readonly property int pictureRadius: 10

    readonly property int plateTime: 100
    readonly property int popupTime: 200

    // Parts of the colour of the text.
    readonly property real rest: 0.08
    readonly property real hover: 0.10
    readonly property real open: 0.16
    readonly property real pressed: 0.20
    readonly property real otherMarks: 0.64
    readonly property real track: 0.26

    // A part of the module that only some applets load, by a Loader.
    function file(name: string): url {
        return Qt.resolvedUrl(name);
    }
    function dark(text: color): bool {
        return text.hslLightness > 0.5;
    }
    function inUse(text: color): real {
        return dark(text) ? 0.14 : 0.11;
    }
    // The second line, #C7C7CC on the dark and #3A3A40 on the light panel.
    function second(text: color): color {
        return Qt.alpha(text, dark(text) ? 0.80 : 0.86);
    }
    // Lines of a sign: 1.5 on the screen at 16, 1.6 at 20, 1.75 at 24.
    function stroke(size: real): real {
        return size <= 16 ? 1.5 : size <= 20 ? 1.6 : 1.75;
    }
}

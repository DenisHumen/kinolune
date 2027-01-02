// SPDX-License-Identifier: MPL-2.0
import QtQuick

// The plates without the C++ part or without OpenGL: one rectangle for every drop, solid, with
// the same places. No blur, no shadow, no necks between drops; the panel works all the same.
Item {
    id: flat

    property color veil
    property color edge
    property real docked: 0
    property real line: 0 // where the upper edge is
    property bool see: false // through the veil; the panel itself has nothing behind it then
    property real hair: 1 // width of the edge
    property var joined: []

    // Drops that overlap are one plate: an overlap must not show through a veil.
    function setDrops(numbers, melt) {
        const plates = [];
        for (let i = 0; i < numbers.length; i += 6) {
            const [x, y, w, h, left, right] = numbers.slice(i, i + 6);
            const last = plates[plates.length - 1];
            if (last && x <= last.x + last.w) {
                last.w = Math.max(last.w, x + w - last.x);
                last.right = right;
            } else {
                plates.push({ x: x, y: y, w: w, h: h, left: left, right: right });
            }
        }
        joined = plates;
    }

    Repeater {
        model: flat.joined
        Rectangle {
            required property var modelData
            x: modelData.x
            y: modelData.y
            width: modelData.w
            height: modelData.h
            topLeftRadius: modelData.left
            bottomLeftRadius: modelData.left
            topRightRadius: modelData.right
            bottomRightRadius: modelData.right
            color: flat.see ? flat.veil : Qt.alpha(flat.veil, 1)
            border.width: flat.docked < 1 ? flat.hair : 0
            border.color: flat.edge
            antialiasing: true
        }
    }
    Rectangle {
        y: flat.line
        width: parent.width
        height: 1
        visible: flat.docked >= 1
        color: flat.edge
    }
}

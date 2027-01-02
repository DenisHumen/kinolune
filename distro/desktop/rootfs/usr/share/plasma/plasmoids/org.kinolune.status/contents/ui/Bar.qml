// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// Volume or brightness: a line 36 high with a sign, a handle and the number. The whole line takes
// the finger; the wheel and the arrows go by 5.
Item {
    id: bar

    property string sign
    property string name
    property real value: 0
    readonly property real minimumValue: 0
    property real maximumValue: 100
    readonly property real stepSize: 5
    property bool dimmed: false // the sound is off: the number stays, the line steps back
    property string signName // the sign is a button of its own, with this name
    readonly property color ink: Kirigami.Theme.textColor

    signal moved(real value)
    signal released
    signal signPressed

    implicitHeight: 36
    activeFocusOnTab: true

    Accessible.role: Accessible.Slider
    Accessible.name: name
    Accessible.focusable: true
    Accessible.onIncreaseAction: step(1)
    Accessible.onDecreaseAction: step(-1)

    function step(count) { put((Math.round(value / stepSize) + count) * stepSize); released(); }
    function put(to) { moved(Math.max(minimumValue, Math.min(maximumValue, Math.round(to)))); }
    Keys.onPressed: event => {
        const count = ({ [Qt.Key_Right]: 1, [Qt.Key_Left]: -1, [Qt.Key_Plus]: 1, [Qt.Key_Minus]: -1, [Qt.Key_PageUp]: 4, [Qt.Key_PageDown]: -4 })[event.key];
        event.accepted = true;
        if (count !== undefined) {
            step(count);
        } else if (event.key === Qt.Key_Home) {
            put(minimumValue);
        } else if (event.key === Qt.Key_End) {
            put(maximumValue);
        } else if (event.key === Qt.Key_Space && signName !== "") {
            signPressed();
        } else {
            event.accepted = false;
        }
    }

    // The handle runs from behind the sign to the end of the line.
    readonly property real from: 38
    readonly property real to: width - 8
    readonly property real place: from + (to - from) * Math.max(0, Math.min(1, (value - minimumValue) / (maximumValue - minimumValue)))
    readonly property bool numberInside: place > width - 52

    Rectangle {
        anchors.fill: parent
        radius: Look.innerRadius
        color: Qt.alpha(bar.ink, touch.containsMouse ? 0.15 : 0.12)
        clip: true
    }
    Item {
        // Round on the left with the line, cut straight under the handle.
        width: bar.place + 8 >= bar.width ? bar.width : bar.place + 6
        height: parent.height
        clip: true
        Rectangle {
            width: bar.width
            height: parent.height
            radius: Look.innerRadius
            color: Qt.alpha(bar.ink, bar.dimmed ? 0.08 : 0.24)
        }
    }
    Rectangle {
        x: bar.place - 2
        anchors.verticalCenter: parent.verticalCenter
        width: 4
        height: 20
        radius: 2
        color: bar.ink
        opacity: bar.dimmed ? 0.5 : 1
    }
    Glyph {
        x: 10
        anchors.verticalCenter: parent.verticalCenter
        name: bar.sign
        size: 20
    }
    PanelText {
        x: bar.numberInside ? bar.place - 12 - width : bar.width - 12 - width
        anchors.verticalCenter: parent.verticalCenter
        text: Math.round(bar.value)
        opacity: bar.dimmed ? 0.6 : 1
    }
    Rectangle {
        anchors.fill: parent
        anchors.margins: -2
        radius: Look.innerRadius + 2
        color: "transparent"
        border.width: 2
        border.color: bar.ink
        visible: bar.activeFocus
    }
    MouseArea {
        id: touch
        property real turned: 0
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true // the page under it scrolls
        function take(x) {
            const part = (x - bar.from) / (bar.to - bar.from);
            bar.put(bar.minimumValue + part * (bar.maximumValue - bar.minimumValue));
        }
        onPressed: mouse => take(mouse.x)
        onPositionChanged: mouse => { if (pressed) take(mouse.x); }
        onReleased: bar.released()
        onWheel: wheel => {
            turned += wheel.angleDelta.y || -wheel.angleDelta.x;
            while (Math.abs(turned) >= 120) {
                bar.step(Math.sign(turned));
                turned -= 120 * Math.sign(turned);
            }
        }
    }
    MouseArea {
        width: 36
        height: parent.height
        enabled: bar.signName !== ""
        visible: enabled
        cursorShape: Qt.PointingHandCursor
        onClicked: bar.signPressed()
    }
}

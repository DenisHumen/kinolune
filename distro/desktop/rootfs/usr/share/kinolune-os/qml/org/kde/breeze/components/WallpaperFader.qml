// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// The wallpaper stays as it is, without blur: the text has a plate of its own.
// While the password is asked for, the picture only steps back a little.
Item {
    id: fader

    property Item clock
    property Item mainStack
    property Item footer
    property Item source
    property real factor: 0
    property bool alwaysShowClock: false

    readonly property bool on: state !== "off"
    readonly property bool clockShown: on || alwaysShowClock

    state: "on"

    // The pages put a soft shadow behind the clock; on our dark picture it is not
    // needed. Not every page has one.
    onClockChanged: {
        if (clock?.shadow) {
            clock.shadow.opacity = 0;
        }
    }

    Rectangle {
        anchors.fill: parent
        color: "#040406"
        opacity: 0.3 * fader.factor
    }

    states: [
        State {
            name: "on"
            PropertyChanges {
                fader.factor: 1
                fader.mainStack.opacity: 1
                fader.footer.opacity: 1
                fader.clock.opacity: 1
            }
        },
        State {
            name: "off"
            PropertyChanges {
                fader.factor: 0
                fader.mainStack.opacity: 0
                fader.footer.opacity: 0
                fader.clock.opacity: fader.alwaysShowClock ? 1 : 0
            }
        }
    ]

    transitions: Transition {
        NumberAnimation {
            targets: [fader, fader.mainStack, fader.footer, fader.clock]
            properties: "opacity,factor"
            duration: Kirigami.Units.longDuration
            easing.type: Easing.OutCubic
        }
    }
}

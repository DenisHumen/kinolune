// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

// A short shake of the whole target. Without animations it only takes no time.
SequentialAnimation {
    id: root

    property Item target
    readonly property Translate shift: Translate {}
    readonly property int step: Math.round(Kirigami.Units.shortDuration / 2)

    onStarted: {
        if (target && !Array.from(target.transform).includes(shift)) {
            target.transform = [shift];
        }
    }

    NumberAnimation { target: root.shift; property: "x"; to: -10; duration: root.step; easing.type: Easing.OutQuad }
    NumberAnimation { target: root.shift; property: "x"; to: 10; duration: root.step; easing.type: Easing.InOutQuad }
    NumberAnimation { target: root.shift; property: "x"; to: -6; duration: root.step; easing.type: Easing.InOutQuad }
    NumberAnimation { target: root.shift; property: "x"; to: 6; duration: root.step; easing.type: Easing.InOutQuad }
    NumberAnimation { target: root.shift; property: "x"; to: 0; duration: root.step; easing.type: Easing.InQuad }
}

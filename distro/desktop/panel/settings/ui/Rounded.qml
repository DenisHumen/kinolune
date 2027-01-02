// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Effects

// Round corners for a picture that has none of its own.
Item {
    layer.enabled: true
    layer.effect: MultiEffect {
        maskEnabled: true
        maskSource: mask
        maskThresholdMin: 0.5
        maskSpreadAtMin: 1
    }
    Rectangle {
        id: mask
        anchors.fill: parent
        radius: 12
        visible: false
        layer.enabled: true
    }
}

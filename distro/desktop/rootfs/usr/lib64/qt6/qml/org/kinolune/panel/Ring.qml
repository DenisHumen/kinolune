// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Shapes

import org.kde.kirigami as Kirigami

// A thin ring with a sign in it: the button and the progress at once, as in the player of the app.
Item {
    id: ring

    property real progress: 0 // 0 to 1
    property string sign: "play"
    property real size: 36
    property real signSize: size / 2
    property real line: 2.5
    property color color: Kirigami.Theme.textColor

    implicitWidth: size
    implicitHeight: size

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        ShapePath {
            strokeWidth: ring.line
            strokeColor: Qt.alpha(ring.color, Look.track)
            fillColor: "transparent"
            PathAngleArc {
                centerX: ring.size / 2; centerY: ring.size / 2
                radiusX: ring.size / 2 - 1.5; radiusY: radiusX
                startAngle: 0; sweepAngle: 360
            }
        }
        ShapePath {
            strokeWidth: ring.progress > 0 ? ring.line : -1
            strokeColor: ring.color
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathAngleArc {
                centerX: ring.size / 2; centerY: ring.size / 2
                radiusX: ring.size / 2 - 1.5; radiusY: radiusX
                startAngle: -90; sweepAngle: 360 * Math.min(1, ring.progress)
            }
        }
    }
    Glyph {
        anchors.centerIn: parent
        name: ring.sign
        size: ring.signSize
        color: ring.color
        filled: true
        stroke: 1.5 * ring.signSize / 24
    }
}

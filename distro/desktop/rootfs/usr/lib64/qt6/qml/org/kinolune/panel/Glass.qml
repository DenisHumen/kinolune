// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kinolune.glass

// The plates drawn by our C++ module, and the choice of the person that it keeps. In a file of its
// own: if the module does not load, only this does not, and PanelHost takes FlatPlates.
Item {
    id: glass

    property var host
    readonly property string view: PanelSettings.view
    readonly property var views: PanelSettings.views
    readonly property int matter: PanelSettings.matter
    readonly property bool solid: PanelSettings.glass === "solid"
    readonly property real pace: PanelSettings.pace
    readonly property bool working: field.working

    function setDrops(numbers, melt) { field.setDrops(numbers, melt); }
    function refresh() { field.refresh(); }
    function choose(id) { PanelSettings.view = id; }

    PlateField {
        id: field
        anchors.fill: parent
        upper: glass.host.margin
        lower: glass.host.margin + glass.host.height
        matter: glass.host.solidness >= 1 ? 0 : glass.matter
        veil: glass.host.veil
        edgeTop: glass.host.edgeTop
        edgeMiddle: glass.host.edgeMiddle
        edgeLow: glass.host.edgeLow
        outline: glass.host.outline
        shadow: glass.host.shadow
        docked: glass.host.docked
        shine: glass.matter === 2 ? (glass.host.dark ? 0.34 : 0.9) : 0
        bend: glass.host.shade.bend
        // Calmer behind clear glass: over pure white (or black) the second line still has 4.5:1.
        contrast: 0.72
        brightness: glass.host.dark ? 0.66 : 1.16
        saturation: 1.25
    }
}

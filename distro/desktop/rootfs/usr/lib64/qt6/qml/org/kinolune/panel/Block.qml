// SPDX-License-Identifier: MPL-2.0
import QtQuick

// What a block and the panel say to each other (DSN-079). A block is an ordinary applet of
// Plasma: its popup, tooltip, menu and settings are those of Plasma, and it also works in a stock
// panel. Plasma wants PlasmoidItem as the root itself, so the contract hangs on it:
//
//     PlasmoidItem {
//         readonly property Block block: Block { sizes: [160, 48] }
//
// Where the block stands and what is under it, it never asks. More: distro/desktop/README.md.
QtObject {
    // The block says: its width at every step of leaving a narrow screen, the full one first.
    // All of them are always right, also those that are not shown.
    required property var sizes
    // The narrowest it can be when it folds into the room that is left (the programs).
    property real least: 48
    // It folds by so much at a time (one program), or a plate of its own would be longer than what
    // is on it.
    property real grain: 1

    // The panel says: which of the sizes is shown, the width to fold into or -1, and the view
    // (PanelView), null in a stock panel; low: a window lies over the whole screen, and the
    // plates under the blocks have joined into one strip at its edge.
    property int level: 0
    property bool low: false
    property real room: -1
    property PanelView view: null

    // Shapes of the view: cellWidth counts in the sizes, the others are only drawn. While the view
    // changes, the panel writes every frame how far they have come, so a cell grows round together
    // with the plate under it.
    property var shape: null
    readonly property real cellWidth: view?.cellWidth ?? Look.cell
    readonly property real drawnCellWidth: shape?.cellWidth ?? cellWidth
    readonly property real cellRadius: shape?.cellRadius ?? view?.cellRadius ?? Look.cellRadius
    readonly property real pictureRadius: shape?.pictureRadius ?? view?.pictureRadius ?? Look.pictureRadius
    // How much of the plate of its own a block has at rest (film, TV mode), 0 to 1.
    readonly property real wells: shape?.wells ?? (view?.wells ?? true ? 1 : 0)
    // For the window of a popup: 8 above the plate and 8 from the side, also over a window. Our panel
    // keeps 8 above its plate for the shadow, and Plasma would measure from there; "floating" means
    // only this for a popup: measured from the button, which ends with the plate.
    function hang(window) {
        if (view !== null && window?.floating !== undefined) {
            window.margin = 8;
            window.floating = true;
        }
    }
}

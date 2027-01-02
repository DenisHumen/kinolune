// SPDX-License-Identifier: MPL-2.0
import QtQuick

// A view of the panel (DSN-079): where the blocks stand and what lies under them. Only data, and
// every value has the one of the whole panel, so a view says only what is different.
// How to add one: distro/desktop/README.md.
QtObject {
    // The blocks of each zone, from left to right: menu, film, tasks, state, clock, tvmode.
    property var zones: ({ left: ["menu", "film"], middle: ["tasks"], right: ["state", "clock", "tvmode"] })
    // Plates: none written is one plate from side to side; otherwise a list of blocks for each.
    property var plates: []
    property real plateGap: 8 // between two plates of one zone
    property real zoneGap: 16 // at least, between the zones
    property real padding: 4 // from the edge of a plate to a block
    property real gap: 4 // between two blocks on one plate
    property real radius: 20

    // Shapes that the blocks take from the view.
    property real cellRadius: 16
    property real cellWidth: 48 // of one program: a round cell wants more room at its sides
    property real pictureRadius: 10
    // Blocks with a plate of their own at rest (film, TV mode): not needed where they have one
    // of glass under them.
    property bool wells: true

    // What gives way on a narrow screen, one step after another: [block, its level].
    property var leaving: [["clock", 1], ["film", 1], ["tvmode", 1], ["film", 2]]
    property string folding: "tasks" // gets the room that is left when all that was not enough

    // Glass: part of the veil over blur, over clear glass, and without either.
    property real veilMatte: 0.82
    property real veilClear: 0.50
    property real veilPlain: 0.94
    // A small dark plate is lost on a dark wallpaper: how much of the colour of the text is mixed
    // into the veil, and how many times stronger its edge is. The light look needs neither.
    property real raise: 0
    property real rim: 1
    property real bend: 22 // how far the edge of clear glass bends what is behind it

    // Motion to this view: seconds of a swing, damping (1 without overshoot), how strongly the
    // drops pull each other, and how much the front edge of a drop runs before the back one.
    property real response: 0.52
    property real damping: 0.88
    property real melt: 64
    property real stretch: 0.16

    // Drawn between the plates and the blocks, over the whole panel; usually nothing.
    property Component backdrop: null
}

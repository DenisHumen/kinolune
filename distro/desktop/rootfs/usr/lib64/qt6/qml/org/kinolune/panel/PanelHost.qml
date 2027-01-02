// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import "places.js" as Places
import "springs.js" as Springs
import "words.js" as Words

// Puts the blocks where the view wants them, draws the plates under them and moves both when the
// view, the room or the blocks change (DSN-079). It knows a block only by its role and sizes.
// The applet org.kinolune.panel owns the blocks; if this file fails, it lines them up itself.
Item {
    id: host

    // [{id, role, sizes, least, grain, item}]; item has x, width, level, room, low, view and shape.
    property var blocks: []
    // 1 floats over the edge of the screen, 0 lies on it: the motion of Plasma itself.
    property real lift: 1
    property bool opaque: false // a window touches the panel
    readonly property bool low: opaque || lift < 0.5 // one plate from side to side of the screen
    property bool ready: false
    // A small picture of the panel in the settings (ViewPicture): the same places and the same
    // motion, drawn plainly, with the view and the glass it is told.
    property bool picture: false
    property string chosen: ""
    property real pace: glass.item?.pace ?? 1 // tests only: slower, to be looked at
    property int pictured: 2 // glass of the picture: 2 clear, 1 matte, 0 solid

    readonly property var plates: glass.status === Loader.Ready && glass.item.working ? glass.item : flat
    property var choices: glass.item?.views ?? []
    readonly property string viewId: chosen || (glass.item?.view ?? "panel")
    property PanelView view: whole
    readonly property bool moving: clock.running

    readonly property real margin: 24 // room for the shadow around the panel, inside the window
    readonly property real side: 8 // between a floating panel and the sides of the screen

    Kirigami.Theme.inherit: true
    readonly property color text: Kirigami.Theme.textColor
    readonly property bool dark: Look.dark(text)
    readonly property real docked: 1 - lift
    property real solidness: 0
    readonly property int matter: picture ? pictured : plates === flat ? 0 : glass.item.matter
    // What the view says about its glass, on the way from the last view to this one.
    readonly property var shades: ["veilClear", "veilMatte", "veilPlain", "bend", "raise", "rim"]
    readonly property var forms: ["cellWidth", "cellRadius", "pictureRadius", "wells"] // of the blocks
    property var shade: ({ veilClear: 0.5, veilMatte: 0.82, veilPlain: 0.94, bend: 22, raise: 0, rim: 1 })
    readonly property real veilPart: matter === 2 ? shade.veilClear + (dark ? 0 : 0.12) : matter === 1 ? shade.veilMatte : glass.item?.solid ? 1 : shade.veilPlain
    readonly property color ground: dark ? Qt.tint(Kirigami.Theme.backgroundColor, Qt.alpha(text, shade.raise * (1 - solidness))) : Kirigami.Theme.backgroundColor
    readonly property color veil: Qt.alpha(ground, veilPart + (1 - veilPart) * solidness)
    readonly property real rim: dark ? shade.rim + (1 - shade.rim) * solidness : 1
    readonly property color edgeTop: dark ? Qt.alpha(text, 0.26 * rim) : "#FFFFFF"
    readonly property color edgeMiddle: Qt.alpha(text, 0.12 * rim)
    readonly property color edgeLow: Qt.alpha(text, dark ? 0.07 * rim : 0.18)
    readonly property color outline: Qt.alpha(text, dark ? 0 : 0.10)
    readonly property color shadow: dark ? Qt.rgba(0, 0, 0, 0.45) : Qt.rgba(0.016, 0.016, 0.024, 0.16)

    // The state of the motion. Objects and not properties: nothing may be bound to them.
    property var springs: ({})
    property var melting: Springs.at(0)
    property var hardening: Springs.at(0)
    property var shading: ({})
    property var placed: null
    property bool travelling: false // between two views, not only a block that grew

    function choose(id) { glass.item?.choose(id); }
    function say(key) { return Words.say(key, Qt.locale().name); }

    function load() {
        const choice = choices.find(c => c.id === viewId);
        let next = null;
        if (choice) {
            const component = Qt.createComponent(choice.source, Component.PreferSynchronous, host);
            next = component.status === Component.Ready ? component.createObject(host) : null;
            if (!(next instanceof PanelView)) {
                console.warn("the view of the panel does not load:", choice.source, component.errorString());
                next = null;
            }
        }
        const last = view;
        view = next ?? whole;
        placed = null; // another order of leaving, so no memory of the last one
        travelling = ready && last !== view;
        if (last !== whole && last !== view) {
            last.destroy(1000);
        }
        arrange();
    }

    function arrange() {
        if (width <= 0 || blocks.length === 0) {
            return;
        }
        placed = Places.place(view, blocks, width, height, placed);
        const shapes = low ? Places.shelf(placed, width, side) : placed.drops;
        const known = {};
        for (const [i, spot] of placed.blocks.entries()) {
            const block = blocks.find(b => b.id === spot.id), shape = shapes[i];
            known[spot.id] = true;
            block.item.view = view;
            block.item.low = low;
            block.item.level = spot.level;
            block.item.room = spot.room;
            block.item.width = spot.width;
            let s = springs[spot.id];
            if (!s) {
                const middle = spot.x + spot.width / 2;
                // A new block comes out of its own middle.
                s = springs[spot.id] = {
                    centre: Springs.at(middle), left: Springs.at(middle), right: Springs.at(middle),
                    radiusLeft: Springs.at(view.radius), radiusRight: Springs.at(view.radius)
                };
            }
            s.gone = false;
            s.centre.to = spot.x + spot.width / 2;
            for (const key of ["left", "right", "radiusLeft", "radiusRight"]) {
                s[key].to = shape[key];
            }
        }
        for (const id in springs) {
            const s = springs[id];
            if (!known[id] && !s.gone) {
                // A block that left: its drop closes where it stood.
                s.gone = true;
                s.left.to = s.right.to = (s.left.x + s.right.x) / 2;
            }
        }
        hardening.to = opaque ? 1 : 0;
        for (const key of shades.concat(forms)) {
            const to = 100 * (key === "wells" && low ? 1 : Number(view[key])); // a spring is made for pixels
            shading[key] = shading[key] ?? Springs.at(to);
            shading[key].to = to;
        }
        if (!ready || Kirigami.Units.longDuration <= 1) {
            jump();
        } else {
            clock.start();
        }
    }

    // "Less motion", the first picture and another size of the screen: at once.
    function jump() {
        for (const id in springs) {
            if (springs[id].gone) {
                delete springs[id];
            } else {
                ["centre", "left", "right", "radiusLeft", "radiusRight"].forEach(key => Springs.settle(springs[id][key]));
            }
        }
        melting.to = 0;
        Springs.settle(melting);
        Springs.settle(hardening);
        Object.values(shading).forEach(Springs.settle);
        clock.stop();
        travelling = false;
        show();
    }

    function tick(seconds) {
        let far = 0, still = true;
        const swing = (spring, response) => {
            if (!Springs.still(spring)) {
                Springs.step(spring, seconds, response, view.damping);
                still = still && Springs.still(spring);
            }
        };
        for (const id in springs) {
            const s = springs[id];
            // The edge in front runs ahead, the one behind stays back: the drop stretches.
            const way = Math.sign(s.centre.to - s.centre.x);
            far = Math.max(far, Math.abs(s.left.to - s.left.x), Math.abs(s.right.to - s.right.x));
            swing(s.centre, view.response);
            swing(s.left, view.response * (1 + way * view.stretch));
            swing(s.right, view.response * (1 - way * view.stretch));
            swing(s.radiusLeft, view.response);
            swing(s.radiusRight, view.response);
            if (s.gone && s.right.x - s.left.x < 2) {
                delete springs[id];
            }
        }
        // Drops pull at each other only while they travel: at rest two plates 8 apart are two.
        melting.to = travelling ? view.melt * Math.min(1, far / 40) : 0;
        swing(melting, 0.18);
        swing(hardening, 0.24);
        Object.values(shading).forEach(spring => swing(spring, view.response));
        show();
        if (still) {
            jump();
        }
    }

    function show() {
        for (const block of blocks) {
            const s = springs[block.id];
            if (s) {
                // Whole pixels at rest, or text and signs are soft.
                const x = s.centre.x - block.item.width / 2;
                block.item.x = Springs.still(s.centre) ? Math.round(x) : x;
            }
        }
        const numbers = [], line = Object.values(springs).filter(s => s.right.x - s.left.x >= 2).sort((a, b) => a.left.x - b.left.x);
        line.forEach((s, i) => {
            // Where a plate has just torn the ends are round at once, as those of a drop.
            const most = Math.min(s.right.x - s.left.x, height) / 2;
            const before = i > 0 ? s.left.x - line[i - 1].right.x : 0, after = i < line.length - 1 ? line[i + 1].left.x - s.right.x : 0;
            numbers.push(margin + s.left.x, margin, s.right.x - s.left.x, height,
                Math.max(0, Math.min(most, Math.max(s.radiusLeft.x, before))), Math.max(0, Math.min(most, Math.max(s.radiusRight.x, after))));
        });
        shade = now(shades, shade);
        const shape = now(forms, blocks[0]?.item.shape);
        for (const block of blocks) {
            block.item.shape = shape;
        }
        solidness = Math.max(0, Math.min(1, hardening.x));
        plates.setDrops(numbers, Math.max(0, melting.x));
    }

    // The same object while nothing has changed: then nobody draws again.
    function now(keys, last) {
        if (!keys.some(key => shading[key] && last?.[key] !== shading[key].x / 100)) {
            return last ?? null;
        }
        const values = {};
        keys.forEach(key => values[key] = Math.max(0, shading[key].x / 100));
        return values;
    }

    onViewIdChanged: load()
    onChoicesChanged: load()
    onBlocksChanged: Qt.callLater(arrange)
    onOpaqueChanged: arrange()
    onLowChanged: arrange()
    onLiftChanged: plates.refresh?.()
    onPlatesChanged: show()
    onWidthChanged: resized()
    onHeightChanged: resized()
    function resized() {
        const was = ready;
        ready = false;
        arrange();
        ready = was;
    }
    // At once to the end of the way.
    function settle() {
        arrange();
        jump();
    }
    Component.onCompleted: {
        load();
        // The blocks get their widths in the first moments; they do not fly to their places.
        if (!picture) {
            settled.start();
        }
    }
    Timer {
        id: settled
        interval: 1500
        onTriggered: host.ready = true
    }

    PanelView { id: whole }

    FrameAnimation {
        id: clock
        onTriggered: host.tick(Math.min(frameTime, 0.05) * pace)
    }

    Loader {
        id: glass
        x: -host.margin
        y: -host.margin
        width: host.width + 2 * host.margin
        height: host.height + 2 * host.margin
        Component.onCompleted: if (!host.picture) setSource("Glass.qml", { host: host })
    }
    FlatPlates {
        id: flat
        x: -host.margin
        y: -host.margin
        width: host.width + 2 * host.margin
        height: host.height + 2 * host.margin
        visible: host.plates === flat
        line: host.margin
        veil: host.veil
        edge: host.edgeMiddle
        docked: host.docked
        see: host.picture
        hair: host.picture ? 2.5 : 1
    }
    Loader {
        anchors.fill: parent
        sourceComponent: host.view.backdrop
    }
}

// SPDX-License-Identifier: MPL-2.0
//
// Where the blocks stand on screens of every width, and the springs, without a screen. Every view
// of the image is tried, so a new one is tested by being there. Started by tests/panel-test.sh:
//   QT_QPA_PLATFORM=offscreen qml-qt6 places_test.qml -- /usr/share/kinolune-os/panel-views/*/View.qml
import QtQuick

import org.kinolune.panel

import "file:///usr/lib64/qt6/qml/org/kinolune/panel/places.js" as Places
import "file:///usr/lib64/qt6/qml/org/kinolune/panel/springs.js" as Springs

QtObject {
    id: test

    property int failed: 0
    function check(right, what) {
        if (!right) {
            failed++;
            console.warn("FAIL:", what);
        }
    }
    function blocks(programs, film) {
        const all = [
            { id: 1, role: "menu", sizes: [48] }, { id: 2, role: "film", sizes: [340, 268, 128] },
            { id: 3, role: "tasks", sizes: [programs * 52 - 4] }, { id: 7, role: "", sizes: [48] },
            { id: 4, role: "state", sizes: [110] }, { id: 5, role: "clock", sizes: [190, 110] }, { id: 6, role: "tvmode", sizes: [140, 48] }
        ];
        all[2].grain = 52;
        return all.filter(b => film || b.role !== "film").map(b => Object.assign({ least: 48 }, b));
    }

    function view(view, name) {
        for (const programs of [3, 7, 13]) {
            for (const film of [true, false]) {
                let before = null, steps = -1;
                for (let width = 3824; width >= 760; width -= 8) {
                    const at = `${name}, ${programs} programs, ${width} px`;
                    const list = blocks(programs, film), now = before = Places.place(view, list, width, 56, before);
                    check(now.blocks.length === list.length, at + ": a block is lost");
                    check(now.steps >= steps, at + ": something came back on a narrower screen");
                    steps = now.steps;
                    now.blocks.forEach((b, i) => {
                        check(Number.isFinite(b.x) && b.width >= 48, at + `: ${b.role} has no place`);
                        check(b.x >= 0 && b.x + b.width <= width + 0.01, at + `: ${b.role} is over the edge`);
                        const next = now.blocks[i + 1];
                        check(!next || b.x + b.width <= next.x + 0.01, at + `: ${b.role} lies on ${next?.role}`);
                        const drop = now.drops[i];
                        check(drop.left <= b.x && drop.right >= b.x + b.width, at + `: ${b.role} sticks out of its plate`);
                    });
                    const tasks = now.blocks.find(b => b.role === "tasks");
                    if (width >= 1904 && programs === 7 && Array.from(view.zones.middle).includes("tasks")) {
                        check(Math.abs(tasks.x + tasks.width / 2 - width / 2) <= 1, at + ": the programs are not in the middle");
                    }
                    check(tasks.room === -1 || (tasks.room - 48) % 52 === 0, at + ": half a program has room");
                    if (width >= 1904 && programs <= 7) {
                        check(now.steps === 0 && tasks.room === -1, at + ": something left a wide screen");
                    }
                }
                // Back to a wide screen everything returns, and with room to spare.
                const list = blocks(programs, film);
                let edge = 760, last = before;
                while (edge < 3824 && last.steps > 0) {
                    edge += 1;
                    last = Places.place(view, list, edge, 56, last);
                }
                check(last.steps === 0, name + ": what left does not come back");
                check(Places.place(view, list, edge - 20, 56, last).steps === 0, name + ": it blinks at " + edge);
            }
        }
    }

    Component.onCompleted: {
        const paths = Qt.application.arguments.filter(a => a.endsWith("View.qml"));
        check(paths.length >= 2, "no views to try");
        for (const path of paths) {
            const component = Qt.createComponent("file://" + path);
            const made = component.status === Component.Ready ? component.createObject(test) : null;
            check(made instanceof PanelView, path + " " + component.errorString());
            if (made) {
                view(made, path.split("/").slice(-2)[0]);
            }
        }
        // The same motion at any number of frames, and it arrives.
        const fine = Springs.at(0), rough = Springs.at(0);
        fine.to = rough.to = 900;
        for (let i = 0; i < 24; i++) Springs.step(fine, 1 / 144, 0.46, 0.84);
        for (let i = 0; i < 4; i++) Springs.step(rough, 1 / 24, 0.46, 0.84);
        check(Math.abs(fine.x - rough.x) < 0.5, `a spring depends on the frames: ${fine.x} and ${rough.x}`);
        // Turned back half way: neither the place nor the speed jumps.
        const speed = fine.v, place = fine.x;
        fine.to = 0;
        Springs.step(fine, 0.001, 0.46, 0.84);
        check(Math.abs(fine.x - place) < Math.abs(speed) * 0.002 + 1 && Math.abs(fine.v - speed) < 250, "a spring that turns back jumps");
        for (let i = 0; i < 200; i++) Springs.step(fine, 1 / 60, 0.46, 0.84);
        check(Springs.still(fine) && fine.x === 0, "a spring does not come to rest");
        console.warn(failed ? "the places are wrong" : `the places of ${paths.length} views are right`);
        Qt.callLater(Qt.exit, failed ? 1 : 0);
    }
}

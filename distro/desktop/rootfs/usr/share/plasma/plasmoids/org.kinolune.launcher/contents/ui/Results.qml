// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Templates as T
import QtQuick.Window

import org.kde.kirigami as Kirigami

import org.kinolune.panel

import "search.js" as Search

// What was found, in groups under each other. The letters stay in the field; this list only knows
// which row is chosen.
ListView {
    id: results

    required property var menu
    required property var films
    readonly property var programs: menu.programs
    readonly property var chosen: rows[currentIndex] ?? null
    readonly property bool canMenu: chosen?.actions !== undefined && chosen.kind !== "sum"
    property var rows: []
    property string shownFor // the text these rows are for
    property bool waiting: false // Enter came before the answer

    model: rows
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    bottomMargin: 8
    highlightFollowsCurrentItem: false
    T.ScrollBar.vertical: Scroller { list: results }
    Accessible.role: Accessible.List

    // Answers come one by one; they are put together once for a frame. Until the first of them is
    // here the rows of the last letter stay, or the list would blink at every key.
    Connections {
        target: results.programs
        function onChanged() { Qt.callLater(results.gather); }
        function onBusyChanged() { Qt.callLater(results.gather); }
        function onFirstKnownChanged() { Qt.callLater(results.gather); }
    }
    readonly property string text: menu.text
    onTextChanged: {
        if (text === "") {
            rows = [];
            shownFor = "";
            waiting = false;
        } else {
            currentIndex = 0;
            Qt.callLater(gather);
        }
    }
    function gather() {
        if (text === "") {
            return;
        }
        const busy = programs?.busy ?? false;
        const found = programs?.found() ?? { programs: [], files: [], settings: [], sum: [] };
        found.films = films.filter(f => Search.starts(f.title, text)).map(f => ({
            kind: "film", title: f.title, picture: f.picture, run: () => { menu.open(f.link); return true; },
            sub: [f.line, f.minutes > 0 ? menu.say("left", f.minutes) : ""].filter(t => t !== "").join(" · ")
        }));
        for (const kind of ["programs", "files", "settings", "sum"]) {
            found[kind].forEach(r => r.kind = kind);
        }
        const next = Search.rows(text, found);
        if (busy && shownFor !== "" && next.length < 2) {
            return;
        }
        const key = all => JSON.stringify(all.map(r => [r.head, r.kind, r.title, r.sub, r.url]));
        const same = shownFor === text && key(rows) === key(next);
        const last = currentIndex, moved = shownFor === text && last > 0;
        shownFor = text;
        if (same) { // newer entries behind the same words: their rows may have moved
            rows.forEach((r, i) => { r.run = next[i].run; r.actions = next[i].actions; });
        } else {
            rows = next;
            currentIndex = moved ? Math.min(last, next.length - 1) : 0;
            positionViewAtBeginning();
        }
        if (waiting && sure()) {
            waiting = false;
            act();
        }
    }
    function step(by) {
        currentIndex = Math.max(0, Math.min(count - 1, currentIndex + by));
        positionViewAtIndex(currentIndex, ListView.Contain);
        if (currentIndex === 0) {
            positionViewAtBeginning();
        }
        currentItem?.Accessible.announce(currentItem.Accessible.name);
    }
    // The chosen row is the answer to what is typed and stays where it is. A slow search for files
    // does not hold up a film or a program.
    function sure() {
        return shownFor === text && (!programs?.busy || programs.firstKnown && ["film", "programs"].includes(chosen?.kind));
    }
    function act(row) {
        if (row === undefined && !sure()) {
            waiting = true;
            return;
        }
        const it = row === undefined ? chosen : rows[row];
        if (!it) {
            return;
        }
        if (it.kind === "look") {
            menu.open("kinolune://search?q=" + encodeURIComponent(text));
        } else if (it.run() !== false) {
            menu.close();
        }
    }
    function menuOf(row, x, y) {
        const it = rows[row];
        if (it && it.actions) {
            menu.ask(menu.actionsOf(it.id ?? "", it.actions(), it.run), itemAtIndex(row), x, y);
        }
    }
    function menuHere() { menuOf(currentIndex); }

    delegate: Item {
        id: row

        required property var modelData
        required property int index
        readonly property bool current: ListView.isCurrentItem
        readonly property string name: modelData.kind === "look" ? results.menu.say("look", results.text) : modelData.title
        readonly property string sub: modelData.kind === "look" ? results.menu.say("lookMore") : modelData.sub ?? ""
        readonly property real above: (index === 0 ? 16 : modelData.head === "" ? 0 : 12) + (modelData.head === "" ? 0 : 22)

        width: ListView.view.width
        height: above + 56
        Accessible.role: Accessible.ListItem
        Accessible.name: [heading.text, name, sub].filter(t => t !== "").join(", ")
        Accessible.onPressAction: results.act(index)

        PanelText {
            id: heading
            x: 12
            y: row.above - 22
            role: "second"
            font.weight: Font.DemiBold
            text: row.modelData.head === "" ? "" : results.menu.say(row.modelData.head)
        }
        Rectangle {
            y: row.above
            width: parent.width
            height: 56
            radius: Look.innerRadius
            color: Qt.alpha(Kirigami.Theme.textColor, area.pressed ? Look.pressed : row.current ? Look.open : 0)

            Item {
                x: 12
                width: 64
                height: parent.height

                Kirigami.ShadowedImage {
                    visible: row.modelData.kind === "film" && status === Image.Ready
                    anchors.centerIn: parent
                    width: 64
                    height: 36
                    radius: 8
                    source: row.modelData.picture ?? ""
                    sourceSize: Qt.size(64 * Screen.devicePixelRatio, 36 * Screen.devicePixelRatio)
                    fillMode: Image.PreserveAspectCrop
                }
                Kirigami.Icon {
                    visible: row.modelData.kind === "programs"
                    anchors.centerIn: parent
                    width: 34
                    height: 34
                    roundToIconSize: false
                    source: visible ? row.modelData.icon : ""
                }
                Glyph {
                    visible: !["programs", "film"].includes(row.modelData.kind) || (row.modelData.kind === "film" && !row.modelData.picture)
                    anchors.centerIn: parent
                    size: 24
                    name: ({ look: "search", settings: "settings", sum: "calculator", film: "movie" })[row.modelData.kind] ?? Search.sign(row.modelData.icon)
                }
            }
            Column {
                anchors.verticalCenter: parent.verticalCenter
                x: 90
                width: parent.width - x - 12 - (hint.visible ? hint.implicitWidth + 16 : 0)
                Row {
                    id: title
                    width: parent.width
                    height: 20
                    Repeater {
                        model: Search.pieces(row.name, row.modelData.kind === "look" ? "" : results.text)
                        PanelText {
                            required property var modelData
                            // The last one that fits is cut; the ones after it have no room at all.
                            width: Math.max(0, Math.min(Math.ceil(implicitWidth), title.width - x))
                            visible: width > 0
                            role: "body"
                            font.pixelSize: 14
                            font.weight: modelData.on ? Font.DemiBold : Font.Normal
                            color: row.current || modelData.on ? Kirigami.Theme.textColor : Look.second(Kirigami.Theme.textColor)
                            text: modelData.text
                        }
                    }
                }
                PanelText {
                    width: parent.width
                    visible: text !== ""
                    role: "second"
                    color: row.current ? Kirigami.Theme.textColor : Look.second(Kirigami.Theme.textColor)
                    text: row.sub
                }
            }
            PanelText {
                id: hint
                visible: row.current
                anchors { right: parent.right; rightMargin: 12; verticalCenter: parent.verticalCenter }
                role: "second"
                color: Kirigami.Theme.textColor
                text: results.menu.say(({ film: "enterWatch", sum: "enterCopy" })[row.modelData.kind] ?? "enterOpen")
            }
            MouseArea {
                id: area
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                // Only a pointer that moves chooses: rows come under a pointer that lies still.
                onPositionChanged: mouse => {
                    const now = mapToGlobal(mouse.x, mouse.y);
                    if (results.pointer.x !== now.x || results.pointer.y !== now.y) {
                        if (results.pointer.x >= 0) {
                            results.currentIndex = row.index;
                        }
                        results.pointer = now;
                    }
                }
                onPressed: mouse => {
                    results.currentIndex = row.index;
                    if (mouse.button === Qt.RightButton) {
                        results.menuOf(row.index, mouse.x, mouse.y + row.above);
                    }
                }
                onPressAndHold: mouse => {
                    mouse.accepted = mouse.source !== Qt.MouseEventNotSynthesized;
                    if (mouse.accepted) {
                        results.menuOf(row.index, mouse.x, mouse.y + row.above);
                    }
                }
                onClicked: mouse => {
                    if (mouse.button === Qt.LeftButton) {
                        results.act(row.index);
                    }
                }
            }
        }
    }
    property point pointer: Qt.point(-1, -1)
}

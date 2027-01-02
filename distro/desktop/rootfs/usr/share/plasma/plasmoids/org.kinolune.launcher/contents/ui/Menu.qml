// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts
import QtQuick.Window

import org.kde.kirigami as Kirigami
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasma5support as P5Support
import org.kde.plasma.plasmoid

import org.kinolune.panel

import "search.js" as Search
import "words.js" as Words

// The popup. It is made at the start of Plasma and kept, so that the Super key only shows it; when
// it closes it goes back to its first state by itself.
FocusScope {
    id: menu

    // "root" is main.qml, which makes this from its file to live on when it does not load.
    readonly property PlasmoidItem applet: root
    readonly property real screenHeight: applet.screenHeight
    readonly property real screenWidth: applet.screenWidth

    readonly property var programs: programsLoader.item // null: the module of Plasma did not load
    readonly property var session: sessionLoader.item
    readonly property string text: field.text.trim()
    readonly property bool searching: text !== ""
    property bool all: false

    // What a screen has room for: the cards go only after the second row of programs.
    readonly property real room: screenHeight - Look.cell - 8 - 2 * 8 - 8
    readonly property var fit: {
        const wishes = films.titles.length > 0 ? [[true, 2], [true, 1], [false, 2], [false, 1]] : [[false, 2], [false, 1]];
        return wishes.find(w => heightOf(...w) <= room) ?? wishes[wishes.length - 1];
    }
    readonly property bool cards: fit[0] && !all && !searching
    readonly property real browseHeight: heightOf(...fit)
    readonly property real fullHeight: all || searching ? Math.max(browseHeight, Math.min(648, room)) : browseHeight
    readonly property real fullWidth: Math.min(776, screenWidth - 16, Math.floor(screenWidth * 0.95)) // Plasma allows 95 %
    function heightOf(cards, rows) { return 189 + (cards ? 239 : 0) + 110 * rows; }

    function say(key, value) { return Words.say(key, Qt.locale().name, value); }
    function close() { applet.expanded = false; }
    // Not Qt.openUrlExternally: for a link that is not of the web the desktop portal asks every
    // time which program shall open it.
    function open(link) {
        if (!programs?.openWith("app.kinolune.desktop", link)) {
            command.connectSource("kde-open '" + String(link).replace(/'/g, "%27") + "'");
        }
        close();
    }
    P5Support.DataSource {
        id: command
        engine: "executable"
        onNewData: source => disconnectSource(source)
    }

    // The theme keeps 8 around a popup.
    Layout.minimumWidth: fullWidth - 16
    Layout.preferredWidth: Layout.minimumWidth
    Layout.maximumWidth: Layout.minimumWidth
    Layout.minimumHeight: fullHeight - 16
    Layout.preferredHeight: Layout.minimumHeight
    Layout.maximumHeight: Layout.minimumHeight
    focus: true

    // 8 above the plate and 8 from the side, also over a window. Our panel keeps 8 above its plate
    // for the shadow, and Plasma would measure from there; "floating" means only this for a popup:
    // measured from the button, which ends with the plate.
    Window.onWindowChanged: {
        if (applet.block.view !== null && Window.window?.floating !== undefined) {
            Window.window.margin = 8;
            Window.window.floating = true;
        }
    }

    Connections {
        target: menu.applet
        function onExpandedChanged() {
            if (menu.applet.expanded) {
                again.stop();
                settle.begin();
                field.input.forceActiveFocus();
            } else {
                again.restart();
            }
        }
    }
    // After the popup has faded: nobody sees it jump, and the next time it is ready.
    Timer {
        id: again
        interval: 250
        onTriggered: menu.reset()
    }
    function reset() {
        field.text = "";
        all = false;
        grid.positionViewAtBeginning();
        grid.currentIndex = 0;
        field.input.forceActiveFocus();
    }

    // A size that changes while the window is still coming to the screen gets lost in Wayland: the
    // window keeps the old one. Looked after for a moment, then silent.
    onFullHeightChanged: settle.begin()
    Timer {
        id: settle
        property int times: 0
        interval: 60
        repeat: true
        function begin() {
            times = 8;
            restart();
        }
        onTriggered: {
            const off = menu.Layout.minimumHeight - menu.height;
            if (menu.applet.expanded && menu.height > 0 && Math.abs(off) >= 1) {
                menu.Window.window.height += off;
            }
            if (--times <= 0) {
                stop();
            }
        }
    }

    Films { id: films }
    Loader {
        id: programsLoader
        Component.onCompleted: setSource("BackendPrograms.qml", { applet: menu.applet })
        Binding {
            target: programsLoader.item
            property: "query"
            value: menu.text
            when: programsLoader.item !== null
        }
    }
    Loader {
        id: sessionLoader
        source: "BackendSession.qml"
    }

    // Keys that the part with the focus has no use for: letters go to the field, arrows to the
    // nearest part in that direction.
    readonly property var stops: [field, ...cardsRow.children, ...topLinks.children, ...lowLinks.children, pinnedButton, allButton, grid, person, lock, leave]
    function go(dx, dy) {
        const from = stops.find(s => s.activeFocus || s === field && field.input.activeFocus);
        if (!from) {
            return false;
        }
        const box = item => {
            const at = item === grid && from === grid ? grid.currentItem : item;
            const p = (at ?? item).mapToItem(menu, 0, 0);
            return { l: p.x, t: p.y, r: p.x + (at ?? item).width, b: p.y + (at ?? item).height };
        };
        const a = box(from);
        if (from === field) { // from where the text begins
            a.r = a.l + 120;
        }
        let best = null, least = Infinity;
        for (const s of stops) {
            if (s === from || s.stop !== true || !s.visible || !s.enabled || (s === grid && grid.count === 0)) {
                continue;
            }
            const b = box(s);
            const along = dx > 0 ? b.l - a.r : dx < 0 ? a.l - b.r : dy > 0 ? b.t - a.b : a.t - b.b;
            const aside = dx ? Math.max(0, b.t - a.b, a.t - b.b) : Math.max(0, b.l - a.r, a.l - b.r);
            const centre = dx ? 0 : Math.abs((b.l + b.r) / 2 - (a.l + a.r) / 2) / 1000;
            if (along < -1 || (dx && aside > 0)) {
                continue;
            }
            if (along + 2 * aside + centre < least) {
                least = along + 2 * aside + centre;
                best = s;
            }
        }
        if (!best) {
            return false;
        }
        if (best === grid) {
            grid.enter((a.l + a.r) / 2 - box(grid).l, dy < 0);
        }
        (best === field ? field.input : best).forceActiveFocus(dy < 0 || dx < 0 ? Qt.BacktabFocusReason : Qt.TabFocusReason);
        return true;
    }
    Keys.onPressed: event => {
        const arrows = { [Qt.Key_Left]: [-1, 0], [Qt.Key_Right]: [1, 0], [Qt.Key_Up]: [0, -1], [Qt.Key_Down]: [0, 1] };
        if (event.key === Qt.Key_Escape) {
            close();
            event.accepted = true;
        } else if (arrows[event.key] && !searching) {
            event.accepted = go(...arrows[event.key]);
        } else if (!field.input.activeFocus && event.text !== "" && event.text >= " " && event.key !== Qt.Key_Delete
                   && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
            field.input.forceActiveFocus();
            field.input.insert(field.input.length, event.text);
            event.accepted = true;
        } else if (!field.input.activeFocus && event.key === Qt.Key_Backspace) {
            field.input.forceActiveFocus();
            event.accepted = true;
        }
    }

    Item {
        id: page
        anchors.fill: parent
        anchors.margins: 8

        Field {
            id: field
            width: parent.width
            hint: menu.say("field")
            clearName: menu.say("clear")
            // While something is typed the arrows choose a result and the letters stay here.
            onKeyed: event => {
                if (!menu.searching) {
                    if ([Qt.Key_Return, Qt.Key_Enter].includes(event.key)) {
                        event.accepted = true;
                    }
                    return;
                }
                const steps = { [Qt.Key_Down]: 1, [Qt.Key_Up]: -1, [Qt.Key_PageDown]: 5, [Qt.Key_PageUp]: -5 };
                if (steps[event.key]) {
                    results.step(steps[event.key]);
                } else if ([Qt.Key_Return, Qt.Key_Enter].includes(event.key)) {
                    if (!event.isAutoRepeat) {
                        results.act();
                    }
                } else if ([Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Menu].includes(event.key)) {
                    results.menuHere();
                } else {
                    return;
                }
                event.accepted = true;
            }
        }

        // Continue watching.
        Item {
            id: watching
            visible: menu.cards
            y: 64
            width: parent.width
            height: 219

            Heading {
                height: 32
                text: menu.say("continue")
            }
            Row {
                id: topLinks
                anchors.right: parent.right
                anchors.rightMargin: -10
                spacing: 4
                Repeater {
                    model: watching.visible ? menu.links : []
                    delegate: link
                }
            }
            Row {
                id: cardsRow
                y: 42
                spacing: 12
                Repeater {
                    model: films.titles
                    FilmCard {
                        required property var modelData
                        film: modelData
                        width: (page.width - 24) / 3
                        remains: modelData.minutes > 0 ? menu.say("left", modelData.minutes) : ""
                        onActivated: menu.open(modelData.link)
                    }
                }
            }
        }

        // Programs.
        Item {
            id: apps
            visible: !menu.searching
            y: menu.cards ? 303 : 64
            width: parent.width
            height: foot.y - 11 - y

            Heading {
                height: 32
                text: menu.say("programs")
            }
            Row {
                anchors.right: parent.right
                spacing: 12
                Row {
                    id: lowLinks
                    spacing: 4
                    Repeater {
                        model: menu.cards ? [] : menu.links
                        delegate: link
                    }
                }
                Item {
                    width: pages.width
                    height: 32
                    visible: menu.programs !== null
                    Rectangle {
                        anchors.fill: parent
                        radius: 8
                        color: Qt.alpha(Kirigami.Theme.textColor, Look.rest)
                    }
                    Row {
                        id: pages
                        padding: 2
                        Choice {
                            id: pinnedButton
                            text: menu.say("pinned")
                            chosen: !menu.all
                            onActivated: menu.show(false)
                        }
                        Choice {
                            id: allButton
                            text: menu.say("all")
                            chosen: menu.all
                            onActivated: menu.show(true)
                        }
                    }
                }
            }
            ProgramGrid {
                id: grid
                menu: menu
                x: -4
                y: 38
                width: parent.width + 8
                height: Math.floor((parent.height - y) / cellHeight) * cellHeight // whole rows
                all: menu.all
                model: menu.all ? menu.programs?.all ?? null : menu.programs?.pinned ?? null
            }
            PanelText {
                role: "body"
                visible: grid.count === 0
                anchors.centerIn: grid
                width: Math.min(420, parent.width)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                color: Look.second(Kirigami.Theme.textColor)
                text: menu.say(menu.programs ? "nonePinned" : "noPrograms")
            }
        }
        Results {
            id: results
            menu: menu
            films: films.titles
            visible: menu.searching
            y: 44
            width: parent.width
            height: foot.y - 11 - y
        }

        Rectangle {
            y: foot.y - 13
            width: parent.width
            height: 1
            color: Qt.alpha(Kirigami.Theme.textColor, 0.10)
        }
        Item {
            id: foot
            anchors.bottom: parent.bottom
            width: parent.width
            height: 32

            Item {
                anchors.fill: parent
                visible: !menu.searching && menu.session !== null
                Plain {
                    id: person
                    x: -4
                    anchors.verticalCenter: parent.verticalCenter
                    height: 40
                    radius: 12
                    text: menu.session?.name ?? ""
                    textLeft: 48
                    maximumWidth: page.width / 3
                    description: menu.say("account")
                    onActivated: {
                        menu.session.account();
                        menu.close();
                    }
                    Rectangle {
                        x: 4
                        y: 4
                        width: 32
                        height: 32
                        radius: 16
                        color: Qt.alpha(Kirigami.Theme.textColor, 0.12)
                        PanelText {
                            anchors.centerIn: parent
                            text: (menu.session?.name ?? "").slice(0, 1).toLocaleUpperCase()
                            visible: face.status !== Image.Ready
                        }
                        Kirigami.ShadowedImage {
                            id: face
                            anchors.fill: parent
                            radius: 16
                            source: menu.session?.face ?? ""
                            sourceSize: Qt.size(96, 96)
                            fillMode: Image.PreserveAspectCrop
                            visible: status === Image.Ready
                        }
                    }
                }
                Row {
                    anchors.right: parent.right
                    anchors.rightMargin: -8
                    spacing: 4
                    Plain {
                        id: lock
                        visible: menu.session?.canLock ?? false
                        sign: "lock"
                        text: menu.say("lock")
                        onActivated: {
                            menu.close();
                            menu.session.lock();
                        }
                    }
                    Plain {
                        id: leave
                        sign: "power"
                        text: menu.say("leave")
                        description: menu.say("leaveMore")
                        onActivated: {
                            menu.close();
                            menu.session.leave();
                        }
                    }
                }
            }
            Row {
                x: 12
                anchors.verticalCenter: parent.verticalCenter
                visible: menu.searching
                spacing: 20
                PanelText { role: "second"; text: menu.say("choose") }
                PanelText { role: "second"; text: menu.say("actions"); visible: results.canMenu }
            }
            PanelText {
                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                visible: menu.searching
                role: "second"
                text: menu.say("close")
            }
        }
    }

    readonly property var links: ["films", "shows", "music"]
    Component {
        id: link
        Plain {
            required property string modelData
            quiet: true
            text: menu.say(modelData)
            onActivated: menu.open("kinolune://library/" + modelData)
        }
    }
    function show(every) {
        all = every;
        grid.positionViewAtBeginning();
        grid.currentIndex = 0;
    }

    component Heading: PanelText {
        role: "heading"
        lineHeight: 32
        Accessible.role: Accessible.Heading
        Accessible.name: text
    }

    // The menu of a program or a result, made when it is asked for: a list of
    // { text, icon, run } or the entries of kicker with what to do with them.
    property var entries: []
    PlasmaExtras.Menu {
        id: actions
        placement: PlasmaExtras.Menu.BottomPosedLeftAlignedPopup
    }
    Instantiator {
        model: menu.entries
        delegate: PlasmaExtras.MenuItem {
            required property var modelData
            text: modelData.text ?? ""
            icon: modelData.icon ?? ""
            separator: modelData.type === "separator"
            section: modelData.type === "title"
            enabled: modelData.type !== "title"
            onClicked: {
                // Kicker says whether its menu has nothing more to show.
                if (modelData.run()) {
                    menu.close();
                }
            }
        }
        onObjectAdded: (index, object) => actions.addMenuItem(object)
        onObjectRemoved: (index, object) => actions.removeMenuItem(object)
    }
    function ask(list, item, x, y) {
        entries = [];
        entries = list.filter((e, i) => e.type !== "separator" || (i > 0 && i < list.length - 1 && list[i - 1].type !== "separator"));
        if (entries.length > 0) {
            actions.visualParent = item;
            x === undefined ? actions.openRelative() : actions.open(x, y);
        }
    }
    // What can be done with a program, wherever it stands.
    function actionsOf(id, own, run, row) {
        const list = [];
        const launcher = String(id);
        if (programs && launcher.startsWith("applications:")) {
            const pinned = programs.isPinned(launcher);
            list.push({ text: say(pinned ? "unpin" : "pin"), icon: pinned ? "window-unpin" : "window-pin",
                run: () => { pinned ? programs.unpin(launcher) : programs.pin(launcher); return false; } });
            const panel = Array.from(Plasmoid.containment?.applets ?? []).find(a => a.pluginName === "org.kinolune.tasks");
            if (panel) {
                const now = Array.from(panel.configuration.launchers ?? []), there = now.includes(launcher);
                list.push({ text: say(there ? "unpinPanel" : "pinPanel"), icon: there ? "window-unpin" : "window-pin",
                    run: () => { panel.configuration.launchers = there ? now.filter(l => l !== launcher) : now.concat(launcher); return false; } });
            }
            if (row !== undefined) {
                if (row > 0) {
                    list.push({ text: say("earlier"), icon: "go-previous", run: () => { programs.move(row, row - 1); return false; } });
                }
                if (row < programs.pinned.count - 1) {
                    list.push({ text: say("later"), icon: "go-next", run: () => { programs.move(row, row + 1); return false; } });
                }
            }
            list.push({ type: "separator" });
        }
        // "Add to panel" would put a loose icon among the blocks of our panel.
        for (const action of own) {
            if (action.actionId !== "addToPanel") {
                list.push({ text: action.text, icon: action.icon, type: action.type, run: () => run(action.actionId, action.actionArgument) });
            }
        }
        return list;
    }
}

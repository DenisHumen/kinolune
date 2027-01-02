// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasmoid

// The menu of a program: what it offers itself, its last files, pinning and its windows.
PlasmaExtras.Menu {
    id: menu

    required property Item program

    placement: PlasmaExtras.Menu.TopPosedLeftAlignedPopup
    onStatusChanged: if (status === PlasmaExtras.Menu.Closed) {
        program.picked = null;
        destroy();
    }

    readonly property Component entry: Component { PlasmaExtras.MenuItem {} }
    function add(text, icon, act) {
        const item = entry.createObject(menu, { text: text, icon: icon });
        item.clicked.connect(act);
        addMenuItem(item);
    }
    function line(text) {
        addMenuItem(entry.createObject(menu, text ? { section: true, text: text } : { separator: true }));
    }

    function fill() {
        const row = program.index, model = program.model, tasks = root.tasks, info = root.programs?.info, windows = program.windows;
        const launcher = model.LauncherUrlWithoutIcon;
        const actions = info?.actions(launcher) ?? [], recent = info?.recent(launcher) ?? [];
        actions.forEach(a => add(a.text, a.icon, () => info.run(launcher, a.id)));
        if (recent.length) {
            line(root.say("recent"));
            recent.forEach(f => add(f.text, f.icon, () => info.open(launcher, f.url)));
        }
        if (actions.length || recent.length) {
            line();
        }
        if (windows.length === 0) {
            add(root.say("start"), "document-open", () => program.press());
        } else if (model.CanLaunchNewInstance && !actions.some(a => /new.?window/i.test(a.id))) {
            add(root.say("newWindow"), "window-new", () => program.another());
        }
        if (String(launcher) !== "") {
            const pinned = tasks.isPinned(row);
            add(root.say(pinned ? "unpin" : "pin"), pinned ? "window-unpin" : "window-pin", () => tasks.pin(row, !pinned));
        }
        if (windows.length === 1) {
            const hidden = windows[0].minimized;
            add(root.say(hidden ? "show" : "hide"), hidden ? "window-restore" : "window-minimize",
                () => hidden ? tasks.show(windows[0]) : tasks.requestToggleMinimized(windows[0].at));
        }
        if (windows.length) {
            line();
            add(windows.length > 1 ? root.say("closeAll", windows.length) : root.say("close"), "window-close",
                () => tasks.requestClose(tasks.makeModelIndex(row)));
        }
        const settings = Plasmoid.internalAction("configure");
        if (settings?.enabled) {
            line();
            add(root.say("configure"), "configure", () => settings.trigger());
        }
    }
}

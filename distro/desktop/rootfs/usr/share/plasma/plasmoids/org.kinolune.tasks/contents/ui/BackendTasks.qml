// SPDX-License-Identifier: MPL-2.0
//
// The only file that knows the private module of Plasma for windows and programs.
import QtQuick

import org.kde.plasma.plasmoid
import org.kde.taskmanager as TaskManager

TaskManager.TasksModel {
    id: tasks

    property var launchers // what is pinned, as it was saved

    signal windowsChanged(int row) // something about the windows of this program is new
    signal pinned

    activity: here.currentActivity
    screenGeometry: Plasmoid.containment.screenGeometry
    filterByCurrentVirtualDesktop: Plasmoid.configuration.showOnlyCurrentDesktop
    filterByScreen: Plasmoid.configuration.showOnlyCurrentScreen
    filterByActivity: true
    sortMode: TaskManager.TasksModel.SortManual
    launchInPlace: true
    separateLaunchers: true
    hideActivatedLaunchers: true
    groupMode: TaskManager.TasksModel.GroupApplications
    groupInline: false
    groupingWindowTasksThreshold: -1

    readonly property var roles: TaskManager.AbstractTasksModel
    readonly property TaskManager.ActivityInfo here: TaskManager.ActivityInfo {}

    onDataChanged: (first, last) => {
        if (first.parent.valid) {
            windowsChanged(first.parent.row);
        } else {
            for (let row = first.row; row <= last.row; row++) {
                windowsChanged(row);
            }
        }
    }
    onLauncherListChanged: pinned()

    // Every window of a program: {at, title, id, active, minimized, used, attention}.
    function windowsOf(row) {
        const program = makeModelIndex(row);
        const list = data(program, roles.IsGroupParent) ? Array.from({ length: rowCount(program) }, (_, i) => makeModelIndex(row, i))
            : data(program, roles.IsWindow) ? [program] : [];
        return list.map(at => ({
            at: at, title: data(at, 0) ?? "", id: String(data(at, roles.WinIdList)?.[0] ?? ""), active: data(at, roles.IsActive) === true,
            minimized: data(at, roles.IsMinimized) === true, used: Number(data(at, roles.LastActivated) ?? 0)
        }));
    }
    function show(window) {
        if (window.minimized) {
            requestToggleMinimized(window.at);
        }
        requestActivate(window.at);
    }
    function isPinned(row) {
        return launcherPosition(data(makeModelIndex(row), roles.LauncherUrlWithoutIcon)) >= 0;
    }
    function pin(row, on) {
        const url = data(makeModelIndex(row), roles.LauncherUrl);
        on ? requestAddLauncher(url) : requestRemoveLauncher(url);
    }

    Component.onCompleted: launcherList = launchers
}

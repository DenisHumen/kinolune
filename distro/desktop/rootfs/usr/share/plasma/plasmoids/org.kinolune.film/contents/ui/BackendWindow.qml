// SPDX-License-Identifier: MPL-2.0
//
// The window of a program, to put it over the whole screen (org.kde.taskmanager). Few players
// know that command of MPRIS. Loaded only while the popup of the player is open.
import QtQuick

import org.kde.taskmanager as TaskManager

TaskManager.TasksModel {
    property string entry // the desktop file of the program
    groupMode: TaskManager.TasksModel.GroupDisabled

    readonly property int row: {
        count;
        for (let i = 0; i < count; i++) {
            if (entry !== "" && data(makeModelIndex(i), TaskManager.AbstractTasksModel.AppId) === entry
                && data(makeModelIndex(i), TaskManager.AbstractTasksModel.IsWindow)) {
                return i;
            }
        }
        return -1;
    }
    function fill() {
        const window = makeModelIndex(row);
        requestActivate(window);
        if (!data(window, TaskManager.AbstractTasksModel.IsFullScreen)) {
            requestToggleFullScreen(window);
        }
    }
}

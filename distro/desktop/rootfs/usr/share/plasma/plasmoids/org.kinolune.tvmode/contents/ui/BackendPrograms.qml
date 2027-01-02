// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.taskmanager as Tasks

// The programs with a window: on every desktop and screen, also the hidden ones.
Tasks.TasksModel {
    groupMode: Tasks.TasksModel.GroupApplications
    filterByVirtualDesktop: false
    filterByScreen: false
    filterByActivity: false

    // As the cross of every window does: a program with an unsaved document asks about it.
    function closeAll() {
        for (let row = count - 1; row >= 0; row--) {
            requestClose(makeModelIndex(row));
        }
    }
}

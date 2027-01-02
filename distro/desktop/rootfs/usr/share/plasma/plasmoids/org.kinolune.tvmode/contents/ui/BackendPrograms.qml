// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.taskmanager as Tasks

// How many programs have a window: on every desktop and screen, also the hidden ones.
Tasks.TasksModel {
    groupMode: Tasks.TasksModel.GroupApplications
    filterByVirtualDesktop: false
    filterByScreen: false
    filterByActivity: false
}

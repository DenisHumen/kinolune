// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.notificationmanager as Notices

// The notices that were not answered, of the notification manager. What pops up on the screen is
// brought there by Plasma's own applet behind our state (org.kinolune.status, BackendTray.qml).
QtObject {
    id: history

    readonly property int unread: model.unreadNotificationsCount
    readonly property int count: model.count
    readonly property int old: model.expiredNotificationsCount

    readonly property Notices.Settings settings: Notices.Settings {}
    readonly property Notices.Notifications model: Notices.Notifications {
        showExpired: true
        showDismissed: true
        showJobs: history.settings.jobsInNotifications
        sortMode: Notices.Notifications.SortByDate
        sortOrder: Qt.DescendingOrder
        groupMode: Notices.Notifications.GroupDisabled
        ignoreBlacklistDuringInhibition: true
        blacklistedDesktopEntries: history.settings.historyBlacklistedApplications
        blacklistedNotifyRcNames: history.settings.historyBlacklistedServices
        urgencies: Notices.Notifications.CriticalUrgency | Notices.Notifications.NormalUrgency
            | (history.settings.lowPriorityHistory ? Notices.Notifications.LowUrgency : 0)
    }

    function read() { model.lastRead = undefined; } // "now"
    function clear() { model.clear(Notices.Notifications.ClearExpired); }
    function isJob(item) { return item.type === Notices.Notifications.JobType; }
    function runs(item) { return isJob(item) && item.jobState !== Notices.Notifications.JobStateStopped; }
    function open(row) { model.invokeDefaultAction(model.index(row, 0), Notices.Notifications.Close); }
    function act(row, name) { model.invokeAction(model.index(row, 0), name, Notices.Notifications.Close); }
    function remove(row) { model.close(model.index(row, 0)); }
    function stop(row) { model.killJob(model.index(row, 0)); }
}

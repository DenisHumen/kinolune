// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.notificationmanager as Notices

// "Do not disturb", of the notification manager; its state is one for the whole of Plasma. The state
// and the clock both load it by Look.file(), so a module that does not load breaks neither.
QtObject {
    readonly property bool quiet: Notices.Server.inhibited
    readonly property bool duringFilms: settings.inhibitNotificationsWhenFullscreen
    readonly property var until: settings.notificationsInhibitedUntil // an invalid date: not asked for
    readonly property bool asked: !isNaN(until?.getTime()) && until.getTime() > Date.now()
    // "Until I turn it off" is a year from now, as in Plasma itself.
    readonly property bool open: asked && until.getTime() - Date.now() > 100 * 86400000
    readonly property Notices.Settings settings: Notices.Settings {}

    function quietUntil(date) {
        settings.notificationsInhibitedUntil = date;
        settings.save();
    }
    function toggle() {
        if (quiet) {
            settings.notificationsInhibitedUntil = undefined;
            settings.revokeApplicationInhibitions();
            settings.fullscreenFocused = false;
            settings.screensMirrored = false;
            settings.save();
        } else {
            const date = new Date();
            date.setFullYear(date.getFullYear() + 1);
            quietUntil(date);
        }
    }
}

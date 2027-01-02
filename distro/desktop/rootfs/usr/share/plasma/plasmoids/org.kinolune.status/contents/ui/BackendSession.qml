// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kcmutils as KCM
import org.kde.plasma.private.sessions

// Settings, sleep and the screen that asks before the computer shuts down.
QtObject {
    readonly property SessionManagement session: SessionManagement {}
    readonly property bool sleeps: session.canSuspend
    readonly property bool shuts: session.canShutdown
    function sleep() { session.suspend(); }
    function shutDown() { session.requestShutdown(SessionManagement.ForcePrompt); }
    function settings(page) { page ? KCM.KCMLauncher.openSystemSettings(page) : KCM.KCMLauncher.openSystemSettings(""); }
}

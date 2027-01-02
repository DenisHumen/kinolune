// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.coreaddons as KCoreAddons
import org.kde.kcmutils as KCM
import org.kde.kworkspace as KWorkspace

// The person, the lock and the leave screen of Plasma. Without these modules the foot is empty.
QtObject {
    readonly property KCoreAddons.KUser user: KCoreAddons.KUser {}
    readonly property KWorkspace.SessionManagement session: KWorkspace.SessionManagement {}

    readonly property string name: user.fullName || user.loginName
    readonly property url face: user.faceIconUrl
    readonly property bool canLock: session.canLock

    function lock() { session.lock(); }
    // The screen with every way to leave, whatever the person set about asking.
    function leave() { session.requestLogoutPrompt(); }
    function account() { KCM.KCMLauncher.openSystemSettings("kcm_users"); }
}

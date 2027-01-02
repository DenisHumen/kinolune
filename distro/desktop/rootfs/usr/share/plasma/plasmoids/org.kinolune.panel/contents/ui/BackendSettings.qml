// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kcmutils as KCM

// A page of the system settings.
Item {
    function openSystemSettings(page) { KCM.KCMLauncher.openSystemSettings(page); }
}

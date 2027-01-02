// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.pipewire.monitor as Monitor

// Whether a program looks through the camera or at the screen now.
QtObject {
    readonly property bool camera: cameras.runningCount > 0
    readonly property bool screen: screens.runningCount > 0
    readonly property Monitor.MediaMonitor cameras: Monitor.MediaMonitor { role: Monitor.MediaRole.Camera }
    readonly property Monitor.MediaMonitor screens: Monitor.MediaMonitor { role: Monitor.MediaRole.Screen }
}

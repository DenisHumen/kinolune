// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.plasma.private.battery
import org.kde.plasma.private.batterymonitor

// Battery and power profiles, of powerdevil.
QtObject {
    id: power

    property bool silent: false
    readonly property bool battery: cells.hasCumulative && cells.percent >= 0
    readonly property int percent: cells.percent
    readonly property bool plugged: cells.pluggedIn
    readonly property bool charging: cells.state === BatteryControlModel.Charging
    readonly property real left: cells.smoothedRemainingMsec // milliseconds, 0 when not known
    readonly property BatteryControlModel cells: BatteryControlModel {}

    readonly property PowerProfilesControl control: PowerProfilesControl { isSilent: power.silent }
    readonly property var profiles: control.isPowerProfileDaemonInstalled ? control.profiles : []
    readonly property string profile: control.activeProfile
    function choose(name) { control.setProfile(name); }
}

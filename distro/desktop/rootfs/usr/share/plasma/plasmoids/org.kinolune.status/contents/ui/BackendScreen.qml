// SPDX-License-Identifier: MPL-2.0
import QtQml
import QtQuick

import org.kde.plasma.private.brightnesscontrolplugin
import org.kde.plasma.workspace.dbus as DBus

// Brightness and night light, of powerdevil and KWin.
QtObject {
    id: screen

    property bool silent: false // no picture on the screen while the popup shows the same
    readonly property bool present: brightness.isBrightnessAvailable && screens.count > 0
    readonly property ScreenBrightnessControl brightness: ScreenBrightnessControl { isSilent: screen.silent }
    readonly property KeyboardBrightnessControl keys: KeyboardBrightnessControl { isSilent: screen.silent }
    readonly property Instantiator screens: Instantiator {
        model: screen.brightness.displays
        QtObject {
            required property string displayName
            required property string label
            required property int brightness
            required property int maxBrightness
            readonly property int percent: maxBrightness > 0 ? Math.round(100 * brightness / maxBrightness) : 0
            // Never quite dark: nobody would find the way back.
            function set(value) { screen.brightness.setBrightness(displayName, Math.max(1, Math.round(value / 100 * maxBrightness))); }
        }
    }

    readonly property DBus.Properties night: DBus.Properties {
        busType: DBus.BusType.Session
        service: "org.kde.KWin.NightLight"
        path: "/org/kde/KWin/NightLight"
        iface: "org.kde.KWin.NightLight"
    }
    readonly property bool nightPresent: Boolean(night.properties.available)
    readonly property bool nightSet: Boolean(night.properties.enabled) // it has a timetable
    readonly property bool nightHeld: NightLightInhibitor.inhibited // put off here
    readonly property bool nightNow: Boolean(night.properties.running) && !Boolean(night.properties.daylight)
    readonly property bool nightAlways: Number(night.properties.mode) === 0
    readonly property var nightNext: new Date(Number(night.properties.scheduledTransitionDateTime) * 1000)
    function holdNight() { NightLightInhibitor.toggleInhibition(); }
}

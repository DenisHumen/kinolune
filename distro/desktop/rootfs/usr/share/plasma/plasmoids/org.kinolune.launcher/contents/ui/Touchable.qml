// SPDX-License-Identifier: MPL-2.0
import org.kinolune.panel

// What the arrows of the menu stop at. The list around it cuts a ring outside of the plate.
Press {
    readonly property bool stop: true

    radius: 8
    well.outside: false
}

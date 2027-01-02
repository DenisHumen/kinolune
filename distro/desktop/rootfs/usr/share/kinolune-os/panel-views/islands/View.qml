// SPDX-License-Identifier: MPL-2.0
import org.kinolune.panel

// The islands (DSN-079): round plates on the wallpaper. Rough still, its own step follows.
PanelView {
    plates: [["menu"], ["film"], ["tasks"], ["state", "clock"], ["tvmode"]]
    radius: 28
    cellRadius: 24
    pictureRadius: 18
    wells: false
    response: 0.5
    damping: 0.86
}

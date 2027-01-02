// SPDX-License-Identifier: MPL-2.0
import org.kinolune.panel

// The islands (DSN-079): round plates on the wallpaper, one for each thing a person looks for.
PanelView {
    plates: [["menu"], ["film"], ["tasks"], ["state", "clock"], ["tvmode"]]
    radius: 28
    cellRadius: 24
    cellWidth: 52
    pictureRadius: 18
    wells: false
    raise: 0.07
    rim: 1.5
    response: 0.56
    damping: 0.82
}
